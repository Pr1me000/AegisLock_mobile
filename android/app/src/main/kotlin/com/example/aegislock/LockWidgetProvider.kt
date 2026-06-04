package com.example.aegislock

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews

class LockWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { updateWidget(context, appWidgetManager, it) }
    }

    companion object {
        fun updateWidget(context: Context, manager: AppWidgetManager, widgetId: Int) {
            val views = RemoteViews(context.packageName, R.layout.widget_lock)

            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0

            // Lock button
            val lockIntent = Intent(context, LockForegroundService::class.java).apply {
                action = LockForegroundService.ACTION_LOCK_NOW
            }
            val lockPi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(context, 0, lockIntent, piFlags)
            } else {
                PendingIntent.getService(context, 0, lockIntent, piFlags)
            }
            views.setOnClickPendingIntent(R.id.widget_lock_btn, lockPi)

            // Unlock button
            val unlockIntent = Intent(context, LockForegroundService::class.java).apply {
                action = LockForegroundService.ACTION_UNLOCK_NOW
            }
            val unlockPi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(context, 1, unlockIntent, piFlags)
            } else {
                PendingIntent.getService(context, 1, unlockIntent, piFlags)
            }
            views.setOnClickPendingIntent(R.id.widget_unlock_btn, unlockPi)

            manager.updateAppWidget(widgetId, views)
        }
    }
}
