package com.openmausbot.android.feature.home

import android.widget.LinearLayout
import com.openmausbot.android.OmbButtonTone
import com.openmausbot.android.OmbM3Components
import com.openmausbot.android.OmbSheetConfig
import com.openmausbot.android.OmbSheetController
import com.openmausbot.android.OmbSheetDetent
import com.openmausbot.android.OmbSpace
import com.openmausbot.android.R
import com.openmausbot.android.SettingsApi
import com.openmausbot.android.core.nav.OmbPageHost
import com.openmausbot.android.core.nav.str
import com.openmausbot.android.core.state.AppState
import org.json.JSONObject

/**
 * "New bot" — the native form the web sidebar opens: a name plus the server's
 * new-bot defaults. The server resolves the rest of the profile
 * (`resolveBotCreationDefaults`), so the request stays small.
 */
class NewBotSheet(private val host: OmbPageHost) {

    fun show() {
        host.openSheet(
            OmbSheetConfig(
                title = host.str(R.string.shell_new_bot_title),
                detent = OmbSheetDetent.HALF,
            ),
        ) { sheet -> content(sheet) }
    }

    private fun content(sheet: OmbSheetController): LinearLayout {
        val ui = host.ui
        val activity = host.activity
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(ui.dp(OmbSpace.L), ui.dp(OmbSpace.S), ui.dp(OmbSpace.L), ui.dp(OmbSpace.XXL))
        }
        column.addView(
            ui.caption(host.str(R.string.shell_new_bot_body)).apply {
                setPadding(0, 0, 0, ui.dp(OmbSpace.S))
            },
        )
        val nameField = OmbM3Components.textField(
            context = activity,
            theme = ui.theme,
            label = host.str(R.string.shell_new_bot_name),
            singleLine = true,
            clearable = true,
            onChanged = {
                // Clear error as soon as the user types.
            },
        )
        nameField.editText.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: android.text.Editable?) {
                if (!s.isNullOrBlank()) {
                    nameField.layout.error = null
                    nameField.layout.isErrorEnabled = false
                }
            }
        })
        column.addView(nameField.layout)

        val defaultLabel = host.str(R.string.shell_new_bot_create)
        lateinit var create: com.google.android.material.button.MaterialButton
        create = OmbM3Components.button(
            context = activity,
            theme = ui.theme,
            label = defaultLabel,
            tone = OmbButtonTone.FILLED,
            heightDp = 48,
        ) {
            val botName = nameField.editText.text?.toString()?.trim().orEmpty()
            if (botName.isEmpty()) {
                nameField.layout.isErrorEnabled = true
                nameField.layout.error = host.str(R.string.shell_new_bot_name_required)
                nameField.editText.requestFocus()
                return@button
            }
            create.isEnabled = false
            create.text = host.str(R.string.shell_new_bot_creating)
            Thread({
                val body = JSONObject().put("name", botName).put("useDefaults", true).toString()
                val result = SettingsApi.call(activity, "POST", "/api/bots", body)
                activity.runOnUiThread {
                    if (result.ok) {
                        host.toast(activity.getString(R.string.shell_new_bot_created, botName))
                        sheet.close()
                        AppState.refreshAll(force = true)
                    } else {
                        create.isEnabled = true
                        create.text = defaultLabel
                        nameField.layout.isErrorEnabled = true
                        nameField.layout.error = result.error ?: host.str(R.string.shell_new_bot_failed)
                    }
                }
            }, "omb-new-bot").start()
        }.apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = ui.dp(OmbSpace.L) }
        }
        column.addView(create)
        return column
    }
}
