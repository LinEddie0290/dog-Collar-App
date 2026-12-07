package com.example.collar_app

import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 12-07：スマホの空き容量（lib/data/storage_info.dart）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "collar_app/storage").setMethodCallHandler { call, result ->
            if (call.method == "freeBytes") {
                result.success(StatFs(filesDir.path).availableBytes)
            } else {
                result.notImplemented()
            }
        }
    }
}
