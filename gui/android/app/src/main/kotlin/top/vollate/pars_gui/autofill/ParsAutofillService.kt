package top.vollate.pars_gui.autofill

import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.view.autofill.AutofillValue
import java.util.regex.Pattern
import top.vollate.pars_gui.R

class ParsAutofillService : AutofillService() {
    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        if (cancellationSignal.isCanceled || Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            callback.onSuccess(null)
            return
        }

        val requester =
            request.fillContexts.lastOrNull()?.structure?.activityComponent?.packageName
        if (requester == packageName) {
            callback.onSuccess(null)
            return
        }

        val parsed = parseRequest(request)
        if (parsed == null) {
            callback.onSuccess(null)
            return
        }

        val matches =
            ParsAutofillNativeBridge.queryCandidates(
                context = this,
                website = parsed.website,
                appName = parsed.appName,
                query = parsed.query,
                limit = 5,
            )
        if (matches == null || cancellationSignal.isCanceled) {
            callback.onSuccess(null)
            return
        }

        val response = FillResponse.Builder()
        for (candidate in matches.candidates) {
            response.addDataset(datasetFor(parsed, matches, candidate))
        }
        // Search is an authenticated dataset, not response-level authentication:
        // the picker returns a Dataset directly to the original form.
        response.addDataset(datasetFor(parsed, matches, candidate = null))
        callback.onSuccess(response.build())
    }

    private fun parseRequest(request: FillRequest): ParsedAutofillRequest? {
        val contexts = request.fillContexts
        val latestStructure = contexts.lastOrNull()?.structure ?: return null
        val latest = ParsAutofillRequestParser.parse(this, latestStructure) ?: return null
        val previous =
            contexts.dropLast(1).asReversed().firstNotNullOfOrNull { context ->
                ParsAutofillRequestParser.parse(this, context.structure)
            }
        val mergedQuery =
            listOfNotNull(previous?.query, latest.query)
                .distinct()
                .joinToString(" ")
                .takeIf { it.isNotBlank() }
        return latest.copy(
            appName = latest.appName ?: previous?.appName,
            website = latest.website ?: previous?.website,
            query = mergedQuery,
        )
    }

    override fun onSaveRequest(
        request: SaveRequest,
        callback: SaveCallback,
    ) {
        callback.onSuccess()
    }

    @Suppress("DEPRECATION")
    private fun datasetFor(
        parsed: ParsedAutofillRequest,
        matches: ParsAutofillMatches,
        candidate: ParsAutofillCandidate?,
    ): Dataset {
        val target = parsed.website ?: parsed.appName
        val presentation =
            ParsAutofillUnlockActivity.presentation(
                context = this,
                title = if (candidate == null) {
                    getString(R.string.autofill_search_title)
                } else {
                    getString(R.string.autofill_candidate_title, candidate.displayName)
                },
                subtitle = when {
                    candidate != null -> candidate.username
                    matches.candidates.isEmpty() -> getString(R.string.autofill_no_matches_title)
                    else -> target ?: getString(R.string.autofill_search_hint)
                },
            )
        val intent =
            ParsAutofillUnlockActivity.autofillIntent(
                context = this,
                path = candidate?.path,
                generation = matches.generation,
                usernameId = parsed.usernameId,
                passwordId = parsed.passwordId,
                target = target,
            )
        val auth =
            ParsAutofillUnlockActivity.pendingIntent(
                context = this,
                requestCode = 31 * candidate?.path.hashCode() + matches.generation.hashCode(),
                intent = intent,
            ).intentSender
        val builder = Dataset.Builder(presentation).setAuthentication(auth)
        if (candidate != null) builder.setId(candidate.path)
        for (id in listOfNotNull(parsed.usernameId, parsed.passwordId).distinct()) {
            if (candidate == null) {
                // Keep search accessible when a username has already been typed.
                builder.setValue(id, null, Pattern.compile(".*"), presentation)
            } else {
                builder.setValue(id, null as AutofillValue?, presentation)
            }
        }
        return builder.build()
    }
}
