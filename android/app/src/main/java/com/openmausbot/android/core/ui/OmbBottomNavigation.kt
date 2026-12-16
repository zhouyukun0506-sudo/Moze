package com.openmausbot.android.core.ui

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.google.android.material.bottomnavigation.BottomNavigationView
import com.google.android.material.navigation.NavigationBarView
import com.openmausbot.android.OmbRadius
import com.openmausbot.android.OmbTheme
import com.openmausbot.android.OmbUi
import com.openmausbot.android.R

/**
 * Shared FlClash-style bottom navigation on the official Material navigation
 * component. The outer frame keeps the snapped floating panel and insets;
 * item selection, active indicator, labels and ripple are owned by MDC.
 */
class OmbBottomNavigation(
    context: Context,
    private var theme: OmbTheme,
    private val onHome: () -> Unit,
    private val onInbox: () -> Unit,
    private val onTasks: () -> Unit,
    private val onMore: () -> Unit,
) : FrameLayout(context) {

    private data class Tab(
        @StringRes val label: Int,
        @DrawableRes val icon: Int,
        val action: () -> Unit,
    )

    private val ui = OmbUi(context, theme)
    private val bar = BottomNavigationView(context)
    private val tabs = listOf(
        Tab(R.string.shell_nav_home, R.drawable.ic_nav_home) { onHome() },
        Tab(R.string.shell_nav_inbox, R.drawable.ic_surface_inbox) { onInbox() },
        Tab(R.string.shell_nav_tasks, R.drawable.ic_nav_tasks) { onTasks() },
        Tab(R.string.shell_nav_more, R.drawable.ic_more) { onMore() },
    )
    private val itemIds = listOf(1, 2, 3, 4)
    private var selected = 0
    private var systemInset = 0

    var onReservedHeightChanged: ((Int) -> Unit)? = null

    init {
        bar.labelVisibilityMode = NavigationBarView.LABEL_VISIBILITY_LABELED
        bar.isItemActiveIndicatorEnabled = true
        bar.itemActiveIndicatorHeight = ui.dp(32)
        bar.itemActiveIndicatorMarginHorizontal = ui.dp(8)
        bar.setItemIconSize(ui.dp(22))
        bar.setPadding(0, ui.dp(4), 0, ui.dp(4))
        bar.minimumHeight = ui.dp(64)
        bar.elevation = ui.dp(2).toFloat()
        bar.clipToOutline = true
        addView(bar, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.BOTTOM
            marginStart = ui.dp(12)
            marginEnd = ui.dp(12)
            topMargin = ui.dp(8)
            bottomMargin = ui.dp(12)
        })
        bar.addOnLayoutChangeListener { _, _, top, _, bottom, _, oldTop, _, oldBottom ->
            if ((bottom - top) != (oldBottom - oldTop)) {
                onReservedHeightChanged?.invoke(reservedHeight())
            }
        }
        tabs.forEachIndexed { index, tab ->
            bar.menu.add(0, itemIds[index], index, context.getString(tab.label)).setIcon(tab.icon)
        }
        bar.setOnItemSelectedListener { item ->
            val index = itemIds.indexOf(item.itemId)
            if (index < 0) return@setOnItemSelectedListener false
            selected = index
            tabs[index].action()
            true
        }
        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
            systemInset = insets.getInsets(WindowInsetsCompat.Type.navigationBars()).bottom
            setPadding(0, 0, 0, systemInset)
            onReservedHeightChanged?.invoke(reservedHeight())
            insets
        }
        retheme(theme)
        setSelected(0)
    }

    fun setSelected(index: Int) {
        selected = index.coerceIn(0, itemIds.lastIndex)
        bar.menu.findItem(itemIds[selected])?.isChecked = true
    }

    fun retheme(next: OmbTheme) {
        theme = next
        ui.theme = next
        bar.setBackgroundColor(Color.TRANSPARENT)
        bar.background = ui.rounded(next.colors.surfaceRaised, OmbRadius.XXL)
        bar.itemActiveIndicatorColor = ColorStateList.valueOf(next.colors.accent)
        bar.itemRippleColor = ColorStateList.valueOf(next.colors.pressRipple)
        val colors = ColorStateList(
            arrayOf(
                intArrayOf(android.R.attr.state_checked),
                intArrayOf(android.R.attr.state_enabled),
                intArrayOf(-android.R.attr.state_enabled),
            ),
            intArrayOf(
                next.colors.accentInk,
                next.colors.sublabel,
                next.withAlpha(next.colors.label, 0.38f),
            ),
        )
        bar.itemIconTintList = colors
        bar.itemTextColor = colors
        setSelected(selected)
    }

    fun reservedHeight(): Int {
        val barH = if (bar.height > 0) bar.height else ui.dp(68)
        return barH + ui.dp(20) + systemInset
    }
}
