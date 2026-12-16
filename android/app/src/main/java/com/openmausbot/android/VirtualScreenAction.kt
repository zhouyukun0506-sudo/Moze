package com.openmausbot.android

/**
 * The one action string that moves Moze's chat virtual screens. Shared by the
 * Flutter host (receiver), the device bridge (agent tool) and any external
 * automation; extras: `tab` (chat|activity|find|files|tasks|browser) and `url`.
 */
object VirtualScreenAction {
    const val ACTION = "com.openmausbot.android.action.VIRTUAL_SCREEN"
    const val EXTRA_TAB = "tab"
    const val EXTRA_URL = "url"
}
