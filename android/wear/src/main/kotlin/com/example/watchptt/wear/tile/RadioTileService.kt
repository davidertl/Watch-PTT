package com.example.watchptt.wear.tile

import android.content.ComponentName
import androidx.wear.protolayout.ActionBuilders
import androidx.wear.protolayout.material3.MaterialScope
import androidx.wear.protolayout.material3.primaryLayout
import androidx.wear.protolayout.material3.text
import androidx.wear.protolayout.material3.textEdgeButton
import androidx.wear.protolayout.modifiers.clickable
import androidx.wear.protolayout.types.layoutString
import androidx.wear.tiles.Material3TileService
import androidx.wear.tiles.RequestBuilders
import androidx.wear.tiles.TileBuilders
import androidx.wear.tiles.tile
import androidx.wear.tiles.timeline
import androidx.wear.tiles.timelineEntry
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearApp
import com.example.watchptt.wear.ui.MainActivity

/** Quick start: a button that opens the app and switches the radio on (ARCHITECTURE 4.1). */
class RadioTileService : Material3TileService() {
    override suspend fun MaterialScope.tileResponse(requestParams: RequestBuilders.TileRequest): TileBuilders.Tile {
        val on = (application as WearApp).container.radio.isOn.value
        val open = clickable(
            action = ActionBuilders.launchAction(
                ComponentName(this@RadioTileService, MainActivity::class.java),
                mapOf(MainActivity.EXTRA_RADIO_ON to ActionBuilders.booleanExtra(true)),
            ),
            id = "radio_on",
        )
        val layout = primaryLayout(
            titleSlot = { text(getString(R.string.app_name).layoutString) },
            mainSlot = {
                text(getString(if (on) R.string.tile_status_on else R.string.tile_status_off).layoutString)
            },
            bottomSlot = {
                textEdgeButton(onClick = open) {
                    text(getString(if (on) R.string.tile_open else R.string.tile_radio_on).layoutString)
                }
            },
        )
        return tile(timeline = timeline(timelineEntry(layout)))
    }
}
