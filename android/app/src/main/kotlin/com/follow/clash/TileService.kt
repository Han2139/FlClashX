package com.follow.clash

import android.os.Build
import android.service.quicksettings.Tile
import com.follow.clash.common.GlobalState
import com.follow.clash.service.ServiceConfig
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
                    ServiceState.runState,
                    ServiceConfig.notificationParams,
                ) { runState, params ->
                    runState to params.title
                }.collect { (runState, profileName) ->
                    updateTile(runState, profileName)
                }
            }
        }
    }

    // Toggle in place so the Quick Settings panel stays open after a tap.
    override fun onClick() {
        super.onClick()
        val toggle = {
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

    override fun onStopListening() {
        scope?.cancel()
        scope = null
        super.onStopListening()
    }

    private fun updateTile(runState: RunState, profileName: String) {
        qsTile?.apply {
            state = when (runState) {
                RunState.STARTED -> Tile.STATE_ACTIVE
                RunState.STARTING, RunState.STOPPING -> Tile.STATE_UNAVAILABLE
                RunState.STOPPED -> Tile.STATE_INACTIVE
            }
            label = if (runState == RunState.STARTED && profileName.isNotBlank()) {
                profileName
            } else {
                getString(com.follow.clash.common.R.string.app_name)
            }
            updateTile()
        }
    }
}
