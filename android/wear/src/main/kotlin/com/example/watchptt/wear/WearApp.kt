package com.example.watchptt.wear

import android.app.Application
import com.example.watchptt.wear.data.AccountRepository
import com.example.watchptt.wear.data.Enrollment
import com.example.watchptt.wear.data.SettingsRepository
import com.example.watchptt.wear.radio.RadioController
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

class WearApp : Application() {
    lateinit var container: WearContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = WearContainer(this)
    }
}

/** Process-wide singletons (manual dependency injection). */
class WearContainer(app: Application) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val httpClient: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .writeTimeout(20, TimeUnit.SECONDS)
        .build()

    val account = AccountRepository(app, scope, httpClient)

    val settings = SettingsRepository(app, scope)

    val radio = RadioController(app, account, settings, httpClient, scope)

    val enrollment = Enrollment(app, account, radio, scope)
}
