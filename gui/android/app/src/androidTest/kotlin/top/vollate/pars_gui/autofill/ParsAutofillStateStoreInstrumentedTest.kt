package top.vollate.pars_gui.autofill

import android.view.View
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ParsAutofillStateStoreInstrumentedTest {
    private val context = ApplicationProvider.getApplicationContext<android.content.Context>()
    private val index = File(context.filesDir, "instrumented-autofill-index.json")
    private val store = File(context.filesDir, "stores/instrumented-autofill")

    @After
    fun cleanup() {
        ParsAutofillStateStore.clear(context)
        index.delete()
        store.deleteRecursively()
    }

    private fun writeSearchIndex() {
        store.mkdirs()
        index.writeText(
            """{
              "version":3,
              "store_id":"instrumented-store",
              "store_name":"Instrumented",
              "store_root":"${store.absolutePath}",
              "generated_at_epoch_seconds":0,
              "entries":[{
                "path":"example.com/alice",
                "display_name":"example.com",
                "service_name":"example.com",
                "username":"alice",
                "path_website":"example.com",
                "enriched_websites":[],
                "autofill_rank":null,
                "updated_at_epoch_seconds":0
              }]
            }""".trimIndent(),
        )
    }

    @Test
    @SdkSuppress(minSdkVersion = 28)
    fun manualSearchWaitsForSelectionBeforeAskingForPassphrase() {
        writeSearchIndex()
        assertTrue(ParsAutofillStateStore.publish(context, "/config", index.path, store.path, null))
        val generation = requireNotNull(ParsAutofillStateStore.read(context).generation)
        val intent = ParsAutofillUnlockActivity.autofillIntent(
            context = context,
            path = null,
            generation = generation,
            usernameId = null,
            passwordId = View(context).autofillId,
            target = "unrelated.example",
        )
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        fun field(name: String) = By.res(context.packageName, name)
        ActivityScenario.launch<ParsAutofillUnlockActivity>(intent).use {
            val query = requireNotNull(device.wait(Until.findObject(field("autofill_search")), 5000))
            assertFalse(device.hasObject(field("autofill_passphrase")))
            query.text = "absent"
            assertTrue(device.wait(Until.hasObject(field("autofill_search_status")), 5000))
            query.text = "alice"
            val result = requireNotNull(device.wait(Until.findObject(By.text("example.com/alice")), 5000))
            assertFalse(device.hasObject(field("autofill_passphrase")))
            result.click()
            val path = device.wait(Until.findObject(field("autofill_passphrase_path")), 5000)
            assertEquals("example.com/alice", path?.text)
            assertTrue(device.hasObject(field("autofill_passphrase")))
        }
    }

    @Test
    fun explicitPublicationEnablesAndClearLeavesFailClosedTombstone() {
        writeSearchIndex()

        assertTrue(
            ParsAutofillStateStore.publish(
                context = context,
                configPath = File(context.filesDir, "pars_config.toml").absolutePath,
                indexPath = index.absolutePath,
                storeRoot = store.absolutePath,
                passphrase = "synthetic-passphrase",
                biometricUnlock = true,
            ),
        )
        val published = ParsAutofillStateStore.read(context)
        assertTrue(published.enabled)
        assertEquals(store.absolutePath, published.storeRoot)
        assertEquals("synthetic-passphrase", published.passphrase)
        assertTrue(published.biometricUnlock)
        assertFalse(published.generation.isNullOrBlank())
        assertTrue(ParsAutofillStateStore.canServe(published, index.exists()))
        assertNull(ParsAutofillStateStore.read(context, includePassphrase = false).passphrase)
        val unmatched = requireNotNull(
            ParsAutofillNativeBridge.queryCandidates(context, "unrelated.example", null, null, 5),
        )
        assertTrue(unmatched.candidates.isEmpty())
        val searched = requireNotNull(
            ParsAutofillNativeBridge.queryCandidates(context, null, null, "ALICE", 100, unmatched.generation),
        )
        assertEquals("example.com/alice", searched.candidates.single().path)

        assertTrue(
            ParsAutofillStateStore.publish(
                context = context,
                configPath = File(context.filesDir, "pars_config.toml").absolutePath,
                indexPath = index.absolutePath,
                storeRoot = store.absolutePath,
                passphrase = "synthetic-passphrase",
                biometricUnlock = false,
            ),
        )
        val withoutBiometrics = ParsAutofillStateStore.read(context)
        assertTrue(withoutBiometrics.enabled)
        assertFalse(withoutBiometrics.biometricUnlock)
        assertNull(withoutBiometrics.passphrase)
        assertNull(
            ParsAutofillNativeBridge.queryCandidates(context, null, null, "alice", 100, unmatched.generation),
        )

        assertTrue(ParsAutofillStateStore.clear(context))
        val cleared = ParsAutofillStateStore.read(context)
        assertFalse(cleared.enabled)
        assertNull(cleared.storeRoot)
        assertNull(cleared.passphrase)
        assertFalse(ParsAutofillStateStore.canServe(cleared, index.exists()))
        assertTrue(index.exists())
        assertNull(
            ParsAutofillNativeBridge.queryCandidates(
                context = context,
                website = "example.com",
                appName = null,
                query = null,
                limit = 10,
            ),
        )
    }

    @Test
    fun tombstoneDuringResolutionRejectsCredentialAndReplacementGetsNewGeneration() {
        store.mkdirs()
        index.writeText("{}")
        assertTrue(
            ParsAutofillStateStore.publish(
                context,
                "/config",
                index.absolutePath,
                store.absolutePath,
                "synthetic",
            ),
        )
        val first = ParsAutofillStateStore.read(context)
        val generation = requireNotNull(first.generation)
        var reads = 0
        val resolution =
            ParsAutofillNativeBridge.resolveCredentialWith(
                path = "example.com/alice",
                generation = generation,
                stateReader = {
                    if (reads++ == 0) {
                        first
                    } else {
                        ParsAutofillStateStore.clear(context)
                        ParsAutofillStateStore.read(context)
                    }
                },
                nativeResolve = {
                    """{"error":null,"credential":{"path":"example.com/alice","username":"alice","password":"synthetic"}}"""
                },
            )
        assertEquals(ParsAutofillResolution.Unavailable, resolution)

        index.writeText("{}")
        assertTrue(ParsAutofillStateStore.publish(context, "/config", index.path, store.path, null))
        val replacement = ParsAutofillStateStore.read(context)
        assertTrue(replacement.enabled)
        assertTrue(replacement.generation != generation)
    }

    @Test
    fun publicationFailsClosedWithoutStoreOrIndex() {
        assertFalse(
            ParsAutofillStateStore.publish(
                context = context,
                configPath = null,
                indexPath = index.absolutePath,
                storeRoot = store.absolutePath,
                passphrase = "synthetic-passphrase",
            ),
        )
        val state = ParsAutofillStateStore.read(context)
        assertFalse(state.enabled)
        assertNull(state.storeRoot)
        assertNull(state.passphrase)
    }
}
