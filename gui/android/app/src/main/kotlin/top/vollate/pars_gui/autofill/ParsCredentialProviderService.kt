package top.vollate.pars_gui.autofill

import android.annotation.TargetApi
import android.app.slice.Slice
import android.app.slice.SliceSpec
import android.credentials.Credential
import android.credentials.ClearCredentialStateException
import android.credentials.CreateCredentialException
import android.credentials.GetCredentialException
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.os.OutcomeReceiver
import android.service.credentials.Action
import android.service.credentials.BeginCreateCredentialRequest
import android.service.credentials.BeginCreateCredentialResponse
import android.service.credentials.BeginGetCredentialRequest
import android.service.credentials.BeginGetCredentialResponse
import android.service.credentials.ClearCredentialStateRequest
import android.service.credentials.CredentialEntry
import android.service.credentials.CredentialProviderService
import top.vollate.pars_gui.R

@TargetApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class ParsCredentialProviderService : CredentialProviderService() {
    override fun onBeginGetCredential(
        request: BeginGetCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginGetCredentialResponse, GetCredentialException>,
    ) {
        if (cancellationSignal.isCanceled) {
            callback.onResult(BeginGetCredentialResponse.Builder().build())
            return
        }
        val options =
            request.beginGetCredentialOptions.filter {
                it.type == Credential.TYPE_PASSWORD_CREDENTIAL
            }
        if (options.isEmpty()) {
            callback.onResult(BeginGetCredentialResponse.Builder().build())
            return
        }

        val origin = request.callingAppInfo?.origin
        val appName = ParsAutofillAppName.resolve(this, request.callingAppInfo?.packageName)
        val matches =
            ParsAutofillNativeBridge.queryCandidates(
                context = this,
                website = origin,
                appName = appName,
                query = null,
                limit = 5,
            )
        val response = BeginGetCredentialResponse.Builder()
        if (matches != null && !cancellationSignal.isCanceled) {
            for (option in options) {
                for (candidate in matches.candidates) {
                    val slice = credentialSlice(candidate, matches.generation)
                    response.addCredentialEntry(CredentialEntry(option, slice))
                }
            }
            val target = origin?.let { Uri.parse(it).host } ?: appName
            response.addAction(searchAction(matches.generation, target))
        }
        callback.onResult(response.build())
    }

    override fun onBeginCreateCredential(
        request: BeginCreateCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginCreateCredentialResponse, CreateCredentialException>,
    ) {
        callback.onResult(BeginCreateCredentialResponse.Builder().build())
    }

    override fun onClearCredentialState(
        request: ClearCredentialStateRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<Void?, ClearCredentialStateException>,
    ) {
        callback.onResult(null)
    }

    private fun searchAction(generation: String, target: String?): Action {
        val pendingIntent = ParsAutofillUnlockActivity.pendingIntent(
            context = this,
            requestCode = generation.hashCode(),
            intent = ParsAutofillUnlockActivity.credentialIntent(this, null, generation, target),
        )
        // The system selector reads the AndroidX provider Action slice contract.
        val prefix = "androidx.credentials.provider.action."
        val builder = Slice.Builder(Uri.EMPTY, SliceSpec("Action", 0))
            .addText(getString(R.string.autofill_search_title), null, listOf(prefix + "HINT_ACTION_TITLE"))
        val action = Slice.Builder(builder)
            .addHints(listOf(prefix + "SLICE_HINT_PENDING_INTENT"))
            .build()
        return Action(builder.addAction(pendingIntent, action, null).build())
    }

    private fun credentialSlice(candidate: ParsAutofillCandidate, generation: String): Slice {
        val uri =
            Uri.Builder()
                .scheme("content")
                .authority(packageName)
                .appendPath("credential")
                .appendPath(candidate.path.hashCode().toString())
                .appendPath(generation)
                .build()
        val pendingIntent =
            ParsAutofillUnlockActivity.pendingIntent(
                context = this,
                requestCode = 31 * candidate.path.hashCode() + generation.hashCode(),
                intent =
                    ParsAutofillUnlockActivity.credentialIntent(
                        this,
                        candidate.path,
                        generation,
                    ),
            )
        val actionSlice =
            Slice.Builder(
                uri.buildUpon().appendPath("action").build(),
                SliceSpec("pars_credential_action", 1),
            )
                .addText(candidate.displayName, null, listOf(Slice.HINT_TITLE))
                .build()

        return Slice.Builder(uri, SliceSpec("CredentialEntry", 1))
            .addText(candidate.displayName, null, listOf(Slice.HINT_TITLE))
            .addText(candidate.username, null, listOf(Slice.HINT_SUMMARY))
            .addAction(pendingIntent, actionSlice, null)
            .build()
    }
}
