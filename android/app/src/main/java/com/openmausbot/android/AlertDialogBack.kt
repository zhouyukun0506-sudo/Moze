package com.openmausbot.android

import android.app.Dialog
import android.os.Build
import android.view.View
import android.window.BackEvent
import android.window.OnBackAnimationCallback
import android.window.OnBackInvokedDispatcher
import androidx.annotation.RequiresApi

internal fun Dialog.enablePredictiveDismiss() {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
        AlertDialogBack.register(this)
    }
}

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
private object AlertDialogBack {
    fun register(dialog: Dialog) {
        val window = dialog.window ?: return
        val view = window.decorView
        val dispatcher = window.onBackInvokedDispatcher ?: return
        val dim = window.attributes.dimAmount
        var direction = 0
        val previewProgress = BackPreviewProgress(view) { progress ->
            view.translationX = direction * view.width * 0.16f * progress
            view.scaleX = 1f - 0.09f * progress
            view.scaleY = view.scaleX
            view.alpha = 1f - 0.35f * progress
            window.setDimAmount(dim * (1f - progress))
        }
        val callback = object : OnBackAnimationCallback {
            override fun onBackStarted(backEvent: BackEvent) {
                view.animate().cancel()
                direction = when (backEvent.swipeEdge) {
                    BackEvent.EDGE_LEFT -> 1
                    BackEvent.EDGE_RIGHT -> -1
                    else -> 0
                }
                previewProgress.start(backEvent.touchX, direction)
            }

            override fun onBackProgressed(backEvent: BackEvent) {
                previewProgress.update(backEvent.touchX, backEvent.progress)
            }

            override fun onBackCancelled() {
                previewProgress.stop()
                view.animate().translationX(0f).scaleX(1f).scaleY(1f).alpha(1f).setDuration(160).start()
                window.setDimAmount(dim)
            }

            override fun onBackInvoked() {
                previewProgress.stop()
                dialog.cancel()
            }
        }
        dispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) = Unit

            override fun onViewDetachedFromWindow(view: View) {
                previewProgress.stop()
                dispatcher.unregisterOnBackInvokedCallback(callback)
                view.removeOnAttachStateChangeListener(this)
            }
        })
    }
}
