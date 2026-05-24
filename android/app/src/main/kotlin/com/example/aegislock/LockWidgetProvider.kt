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

            // Lock button → triggers lock command via service
            val lockIntent = Intent(context, LockForegroundService::class.java).apply {
                action = LockForegroundService.ACTION_LOCK_NOW
            }
            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
            val lockPi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(context, 0, lockIntent, piFlags)
            } else {
                PendingIntent.getService(context, 0, lockIntent, piFlags)
            }
            views.setOnClickPendingIntent(R.id.widget_lock_btn, lockPi)

            manager.updateAppWidget(widgetId, views)
        }
    }
}
