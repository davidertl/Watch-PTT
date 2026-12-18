package com.example.watchptt.wear.radio

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest

/**
 * Requests Wi-Fi while the radio is on (ARCHITECTURE 4.3: the Bluetooth proxy to the phone may
 * only offer a few KB/s) and binds the process to it. The CPU is kept awake separately by the
 * partial wake lock of [RadioService].
 */
class WifiKeeper(context: Context, private val onNetworkChanged: () -> Unit) {
    private val connectivity = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private var callback: ConnectivityManager.NetworkCallback? = null

    @Synchronized
    fun acquire() {
        if (callback != null) return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (connectivity.bindProcessToNetwork(network)) onNetworkChanged()
            }

            override fun onLost(network: Network) {
                if (connectivity.boundNetworkForProcess == network) {
                    connectivity.bindProcessToNetwork(null)
                    onNetworkChanged()
                }
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        try {
            connectivity.requestNetwork(request, cb)
            callback = cb
        } catch (e: RuntimeException) {
            // SecurityException/TooManyRequestsException: continue on the default network.
        }
    }

    @Synchronized
    fun release() {
        val cb = callback ?: return
        callback = null
        runCatching { connectivity.unregisterNetworkCallback(cb) }
        connectivity.bindProcessToNetwork(null)
    }
}
