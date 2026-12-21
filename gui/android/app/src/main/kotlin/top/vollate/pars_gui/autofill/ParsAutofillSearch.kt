package top.vollate.pars_gui.autofill

import android.app.Activity
import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.ListView
import android.widget.TextView
import androidx.core.widget.doAfterTextChanged
import java.util.concurrent.ExecutorService
import top.vollate.pars_gui.R

// Only public index data is read here. The original activity owns the form IDs,
// authorization, and final response for both Autofill and Credential Manager.
internal fun Activity.showAutofillSearch(
    generation: String,
    target: String?,
    executor: ExecutorService,
    onCancel: () -> Unit,
    onSelect: (String) -> Unit,
) {
    setContentView(R.layout.pars_autofill_search)
    val root = findViewById<View>(R.id.autofill_search_root)
    val input = findViewById<EditText>(R.id.autofill_search)
    val status = findViewById<TextView>(R.id.autofill_search_status)
    val results = findViewById<ListView>(R.id.autofill_search_results)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        window.setDecorFitsSystemWindows(false)
        root.setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(WindowInsets.Type.ime() or WindowInsets.Type.systemBars())
            root.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
    }
    if (!target.isNullOrBlank()) {
        findViewById<TextView>(R.id.autofill_search_title).text =
            getString(R.string.autofill_fill_for, target)
    }
    findViewById<View>(R.id.autofill_search_cancel).setOnClickListener { onCancel() }

    val adapter = object : ArrayAdapter<ParsAutofillCandidate>(this, R.layout.pars_autofill_presentation) {
        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val row = convertView ?: layoutInflater.inflate(R.layout.pars_autofill_presentation, parent, false)
            val candidate = requireNotNull(getItem(position))
            row.findViewById<TextView>(R.id.autofill_title).apply {
                maxLines = Int.MAX_VALUE
                text = candidate.path
            }
            row.findViewById<TextView>(R.id.autofill_subtitle).apply {
                maxLines = Int.MAX_VALUE
                text = candidate.username
            }
            return row
        }
    }
    results.adapter = adapter
    results.setOnItemClickListener { _, _, position, _ ->
        if (position !in 0 until adapter.count) return@setOnItemClickListener
        getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(input.windowToken, 0)
        onSelect(requireNotNull(adapter.getItem(position)).path)
    }

    var revision = 0
    val search = Runnable {
        if (!input.isAttachedToWindow || isFinishing || isDestroyed) return@Runnable
        val request = revision
        val query = input.text.toString().trim()
        executor.execute {
            // Do not include the destination in a manual query: an exact website
            // match would outrank the user's search even if it didn't match it.
            val matches = ParsAutofillNativeBridge.queryCandidates(
                context = this,
                website = null,
                appName = null,
                query = query,
                limit = 100,
                expectedGeneration = generation,
            )
            runOnUiThread {
                if (request != revision || !input.isAttachedToWindow || isFinishing || isDestroyed) {
                    return@runOnUiThread
                }
                if (matches == null || !ParsAutofillNativeBridge.isCurrent(this, generation)) {
                    onCancel()
                    return@runOnUiThread
                }
                adapter.addAll(matches.candidates)
                status.visibility = if (adapter.isEmpty) View.VISIBLE else View.GONE
            }
        }
    }
    input.doAfterTextChanged { text ->
        revision++
        input.removeCallbacks(search)
        adapter.clear()
        status.visibility = View.GONE
        if (!text.isNullOrBlank()) input.postDelayed(search, 180)
    }
    input.requestFocus()
    input.post {
        getSystemService(InputMethodManager::class.java)?.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
    }
}
