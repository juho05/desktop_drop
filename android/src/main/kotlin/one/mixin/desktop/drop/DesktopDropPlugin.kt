package one.mixin.desktop.drop

import android.app.Activity
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import android.view.DragEvent
import android.view.View
import android.view.ViewGroup
import androidx.annotation.NonNull
import androidx.annotation.RequiresApi
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

class DesktopDropPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {

    companion object {
        private const val TAG = "DesktopDropPlugin"

        /// Directory below the app's cache dir that dropped items are copied
        /// into. Nothing here is removed on its own: the app owns the copies
        /// once a drop is reported, and only it knows when they are no longer
        /// in use, so it empties the folder through `clearReceivingCache`.
        private const val DROPS_DIR = "Drops"
    }

    private var channel: MethodChannel? = null

    private var dragView: View? = null
    private var activity: Activity? = null

    /// The application context, kept for as long as the engine is attached:
    /// the cache directory is reachable without an activity.
    private var context: Context? = null

    /// Dropped content is copied off the main thread; a drag listener that
    /// blocks freezes the drag animation of the app being dragged from.
    private var executor: ExecutorService? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private val dragListener = View.OnDragListener { _, event ->
        val channel = channel ?: return@OnDragListener false
        when (event.action) {
            DragEvent.ACTION_DRAG_ENTERED -> {
                channel.invokeMethod("entered", listOf(event.x, event.y))
            }
            DragEvent.ACTION_DRAG_LOCATION -> {
                channel.invokeMethod("updated", listOf(event.x, event.y))
            }
            DragEvent.ACTION_DRAG_EXITED -> {
                channel.invokeMethod("exited", null)
            }
            DragEvent.ACTION_DROP -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    activity?.let { handleDrop(event, channel, it) }
                }
            }
        }
        return@OnDragListener true
    }

    @RequiresApi(Build.VERSION_CODES.N)
    private fun handleDrop(event: DragEvent, channel: MethodChannel, activity: Activity) {
        val clipData = event.clipData
        if (clipData == null || clipData.itemCount == 0) {
            channel.invokeMethod("performOperation_android", emptyList<Any>())
            return
        }

        val uris = (0 until clipData.itemCount).mapNotNull { clipData.getItemAt(it)?.uri }
        if (uris.isEmpty()) {
            channel.invokeMethod("performOperation_android", emptyList<Any>())
            return
        }

        // The grant covers every URI in this drop and dies with `release()`.
        // It has to outlive the copying below, so it is released there rather
        // than here: a URI read after the release fails with a SecurityException.
        val permission = activity.requestDragAndDropPermissions(event)
        if (permission == null) {
            Log.e(TAG, "handleDrop: drag and drop permissions were denied")
            channel.invokeMethod("performOperation_android", emptyList<Any>())
            return
        }

        val context = activity.applicationContext
        val executor = executor
        if (executor == null) {
            permission.release()
            return
        }
        executor.execute {
            // The drop is always reported, even when nothing could be copied:
            // a listener that never hears back is left showing the drag state.
            val items = try {
                resolve(uris, context)
            } catch (e: Exception) {
                Log.e(TAG, "handleDrop: failed to resolve the dropped items", e)
                emptyList()
            } finally {
                permission.release()
            }
            mainHandler.post {
                // The engine may have detached while the copies were running.
                this.channel?.invokeMethod("performOperation_android", items)
            }
        }
    }

    /// Resolve dropped [uris] to paths this app can open with `dart:io`.
    ///
    /// A `content://` URI is a Storage Access Framework handle, not a path, and
    /// stays readable only as long as the drop's permission grant is held, so
    /// its bytes are copied into the cache directory. A `file://` URI already
    /// names a readable path and is passed through untouched.
    ///
    /// An item that cannot be copied is left out, so the drop is reported
    /// smaller than it was rather than carrying a path that fails to open.
    private fun resolve(uris: List<Uri>, context: Context): List<Map<String, Any>> {
        val destination = lazy { makeUniqueDestination(context) }
        val items = mutableListOf<Map<String, Any>>()
        uris.forEachIndexed { index, uri ->
            if (uri.scheme == "file") {
                val path = uri.path
                if (path == null) {
                    Log.e(TAG, "resolve: dropped file URI $index has no path")
                    return@forEachIndexed
                }
                items.add(item(path, File(path).isDirectory, fromPromise = false))
                return@forEachIndexed
            }
            val copied = copy(uri, context, destination.value, index) ?: return@forEachIndexed
            items.add(item(copied.absolutePath, isDirectory = false, fromPromise = true))
        }
        if (items.size < uris.size) {
            Log.w(
                TAG,
                "reporting ${items.size} of ${uris.size} dropped item(s); " +
                    "the rest could not be read"
            )
        }
        return items
    }

    /// One dropped item, in the shape `lib/src/channel.dart` decodes.
    private fun item(path: String, isDirectory: Boolean, fromPromise: Boolean) = mapOf(
        "path" to path,
        "isDirectory" to isDirectory,
        "fromPromise" to fromPromise
    )

    /// Copy the content behind [uri] into its own numbered folder below
    /// [destination], so that items sharing a filename don't overwrite each
    /// other. Returns null when the content cannot be read.
    private fun copy(uri: Uri, context: Context, destination: File, index: Int): File? {
        return try {
            val folder = File(destination, index.toString())
            if (!folder.isDirectory && !folder.mkdirs()) {
                Log.e(TAG, "copy: could not create a folder for dropped item $index")
                return null
            }
            val target = File(folder, displayName(uri, context))
            context.contentResolver.openInputStream(uri).use { input ->
                if (input == null) {
                    Log.e(TAG, "copy: no input stream for dropped item $index")
                    return null
                }
                target.outputStream().use { output -> input.copyTo(output) }
            }
            target
        } catch (e: Exception) {
            // Anything the provider throws — SecurityException, FileNotFound,
            // IO, or an OperationCanceledException from the cursor — costs this
            // one item, not the whole drop.
            Log.e(TAG, "copy: failed to copy dropped item $index", e)
            null
        }
    }

    /// The name to report a dropped item under.
    ///
    /// A content URI carries no filename, so the provider is asked for the one
    /// the user knows the document by; its last path segment (an opaque
    /// document id, for a SAF provider) is the fallback.
    private fun displayName(uri: Uri, context: Context): String {
        val name = try {
            context.contentResolver.query(
                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
            )?.use { cursor ->
                val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (column >= 0 && cursor.moveToFirst()) cursor.getString(column) else null
            }
        } catch (e: Exception) {
            Log.w(TAG, "displayName: could not query the name of $uri", e)
            null
        }
        val sanitized = sanitized(name ?: uri.lastPathSegment)
        return sanitized.ifEmpty { UUID.randomUUID().toString() }
    }

    /// Reduce a name chosen by another app to a single visible path component.
    ///
    /// The name is untrusted: separators would let it escape the drop folder,
    /// and a leading dot would hide the file from the app that receives it.
    private fun sanitized(name: String?): String {
        if (name == null) return ""
        return name.replace('/', '_')
            .replace(':', '_')
            .trim()
            .trimStart('.')
    }

    /// Create a per-drop destination directory, so that separate drops of the
    /// same file name cannot collide.
    private fun makeUniqueDestination(context: Context): File {
        val base = File(context.cacheDir, DROPS_DIR)
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss_SSS'Z'", Locale.US).format(Date())
        base.mkdirs()

        // The stamp is only millisecond-precise, so two drops can land on the
        // same one. Each directory is created exclusively and uniquified until
        // it is ours: sharing one would let the second drop's items overwrite
        // the first's, which then get reported as missing.
        for (attempt in 0 until 32) {
            val name = if (attempt == 0) stamp else "${stamp}_$attempt"
            val destination = File(base, name)
            if (destination.mkdir()) {
                return destination
            }
        }

        val fallback = File(base, "${stamp}_${UUID.randomUUID()}")
        fallback.mkdirs()
        return fallback
    }

    override fun onAttachedToEngine(@NonNull flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "desktop_drop")
        channel?.setMethodCallHandler(this)
        context = flutterPluginBinding.applicationContext
        executor = Executors.newSingleThreadExecutor()
    }

    override fun onMethodCall(@NonNull call: MethodCall, @NonNull result: Result) {
        when (call.method) {
            "clearReceivingCache" -> clearReceivingCache(result)
            else -> result.notImplemented()
        }
    }

    /// Delete the copies made of dropped content, and nothing else: only
    /// [DROPS_DIR] is removed, so items dropped as `file://` URIs — the user's
    /// own files, reported in place — are left alone.
    private fun clearReceivingCache(result: Result) {
        val context = context
        val executor = executor
        if (context == null || executor == null) {
            // The engine is detaching; no copy can be running either.
            result.success(null)
            return
        }
        val drops = File(context.cacheDir, DROPS_DIR)
        // Queued behind the copies of any drop still in flight, so that a
        // half-written drop cannot survive the clear.
        executor.execute {
            if (!drops.deleteRecursively() && drops.exists()) {
                Log.w(TAG, "clearReceivingCache: could not delete all of $drops")
            }
            mainHandler.post { result.success(null) }
        }
    }

    override fun onDetachedFromEngine(@NonNull binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
        // Copies already in flight still run to completion, so that the
        // permission each one holds is released.
        executor?.shutdown()
        executor = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        val content = binding.activity.findViewById<ViewGroup>(android.R.id.content)
        if (content == null) {
            Log.e(TAG, "onAttachedToActivity: can not find android.R.id.content")
            return
        }
        content.setOnDragListener(dragListener)
        dragView = content
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    }

    override fun onDetachedFromActivity() {
        dragView?.setOnDragListener(null)
        activity = null
    }
}
