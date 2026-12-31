package dev.myniqx.dlx_ui

import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    // Not the activity's own engine: downloads go on after the activity is gone.
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        AppHost.engine(context)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppHost.activity = this
        // A recreated activity gets its old intent again.
        if (savedInstanceState == null) receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    override fun onStart() {
        super.onStart()
        AppHost.visible = true
    }

    override fun onStop() {
        AppHost.visible = false
        super.onStop()
    }

    override fun onDestroy() {
        if (AppHost.activity === this) AppHost.activity = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        AppHost.onPermissionResult(requestCode)
    }

    private fun receive(intent: Intent?) {
        // Opening dlx from the recent apps repeats the intent it started with.
        val repeated = Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY
        if (intent?.action != Intent.ACTION_SEND || intent.flags and repeated != 0) return
        intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.let { AppHost.share(it.toString()) }
    }
}
