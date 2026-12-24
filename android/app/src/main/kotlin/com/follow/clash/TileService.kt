package com.follow.clash

import android.os.Build
import android.service.quicksettings.Tile
import androidx.core.content.ContextCompat
import com.follow.clash.common.GlobalState
import com.follow.clash.common.intent
import com.follow.clash.service.ACTION_TILE_PREWARM
import com.follow.clash.service.ProxyService
import com.follow.clash.service.ServiceConfig
import com.follow.clash.service.VpnService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

class TileService : android.service.quicksettings.TileService() {
    private var scope: CoroutineScope? = null

    override fun onStartListening() {
        super.onStartListening()
        scope?.cancel()
        // Not Main.immediate: the state is published under the run lock, and updateTile calls the system.
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main).also { scope ->
            scope.launch {
                combine(
                    ServiceState.tileState,
                    ServiceConfig.notificationParams,
                ) { tileState, params ->
                    tileState to params.title
                }.collect { (tileState, profileName) ->
                    updateTile(tileState, profileName)
                }
            }
        }
    }

    // Toggle in place so the Quick Settings panel stays open after a tap.
    // On cold start, Core.quickSetup() takes several seconds before ServiceRunner binds the
    // service, so promote the target service into foreground synchronously inside onClick()
    // while Android's TileService FGS exemption window is active.
    override fun onClick() {
        super.onClick()
        val toggle = {
            if (!ServiceState.isRunRequested) {
                prewarmForegroundService()
            }
            GlobalState.launch {
                ServiceState.handleToggleAction()
            }
            Unit
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE && isLocked) {
            unlockAndRun(toggle)
        } else {
            toggle()
        }
    }

    private fun prewarmForegroundService() {
        runCatching {
            val enableVpn = application.storedState.shared.vpnOptions?.enable != false
            val serviceIntent = (if (enableVpn) VpnService::class else ProxyService::class).intent.apply {
                action = ACTION_TILE_PREWARM
            }
            ContextCompat.startForegroundService(this, serviceIntent)
        }.onFailure { error ->
            GlobalState.log("Unable to prewarm foreground service from tile: $error")
        }
    }

    override fun onStopListening() {
        scope?.cancel()
        scope = null
        super.onStopListening()
    }

    private fun updateTile(tileState: TileState, profileName: String) {
        qsTile?.apply {
            state = when (tileState) {
                TileState.ACTIVE -> Tile.STATE_ACTIVE
                TileState.INACTIVE -> Tile.STATE_INACTIVE
                TileState.UNAVAILABLE -> Tile.STATE_UNAVAILABLE
            }
            label = if (tileState == TileState.ACTIVE && profileName.isNotBlank()) {
                profileName
            } else {
                getString(com.follow.clash.common.R.string.app_name)
            }
            updateTile()
        }
    }
}
