#include "include/desktop_drop/desktop_drop_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#include <gtk/gtk.h>
#include <stdlib.h>
#include <sys/utsname.h>

#define DESKTOP_DROP_PLUGIN(obj) \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), desktop_drop_plugin_get_type(), \
                              DesktopDropPlugin))

struct _DesktopDropPlugin {
  GObject parent_instance;
};

static gboolean isKDE = FALSE;
static gboolean ignoreNext = FALSE;

G_DEFINE_TYPE(DesktopDropPlugin, desktop_drop_plugin, g_object_get_type())

// GTK only advertises the portal targets when it could reach the portal, so a
// drop that negotiates the portal target must be resolvable. The plugin adds
// the target itself and has to apply the same gate, otherwise a portal drop
// resolves to nothing instead of falling back to STRING or text/uri-list.
static gboolean file_transfer_portal_available() {
  g_autoptr(GDBusProxy) proxy = g_dbus_proxy_new_for_bus_sync(
      G_BUS_TYPE_SESSION, G_DBUS_PROXY_FLAGS_NONE, nullptr,
      "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents",
      "org.freedesktop.portal.FileTransfer", nullptr, nullptr);
  if (proxy == nullptr) {
    return FALSE;
  }
  g_autofree gchar *owner = g_dbus_proxy_get_name_owner(proxy);
  return owner != nullptr;
}

static gchar **retrieve_portal_files(const gchar *key) {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (bus == nullptr) {
    g_warning("desktop_drop: no session bus: %s", error->message);
    return nullptr;
  }

  GVariantBuilder options;
  g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);

  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
      bus, "org.freedesktop.portal.Documents",
      "/org/freedesktop/portal/documents",
      "org.freedesktop.portal.FileTransfer", "RetrieveFiles",
      g_variant_new("(sa{sv})", key, &options), G_VARIANT_TYPE("(as)"),
      // Default timeout. The call may have to activate xdg-document-portal,
      // which can take longer than a second on a cold session.
      G_DBUS_CALL_FLAGS_NONE, -1, nullptr, &error);
  if (reply == nullptr) {
    g_warning("desktop_drop: RetrieveFiles failed: %s", error->message);
    return nullptr;
  }

  gchar **files = nullptr;
  g_variant_get(reply, "(^as)", &files);
  return files;
}

void on_drag_data_received(GtkWidget *widget, GdkDragContext *drag_context,
                           gint x, gint y, GtkSelectionData *sdata, guint info,
                           guint time, gpointer user_data) {
  auto *channel = static_cast<FlMethodChannel *>(user_data);
  const gchar *method_name = "performOperation_linux";

  // The portal target carries a transfer key instead of URIs.
  g_autofree gchar *target_name = gdk_atom_name(gtk_selection_data_get_target(sdata));
  gboolean is_portal = target_name != nullptr &&
                       strcmp(target_name, "application/vnd.portal.filetransfer") == 0;
  if (is_portal) {
    method_name = "performOperation_portal";
  }

  // Selection data is not guaranteed to be NUL-terminated.
  gint length = gtk_selection_data_get_length(sdata);
  if (length < 0) {
    return;
  }
  g_autofree gchar *payload = g_strndup(
      reinterpret_cast<const gchar *>(gtk_selection_data_get_data(sdata)), length);

  double point[] = {double(x), double(y)};
  g_autoptr(FlValue) args = fl_value_new_list();

  if (is_portal) {
    // Resolve before returning. GTK calls gtk_drag_finish() once this handler
    // returns and the drag source then drops the transfer.
    g_strstrip(payload);
    g_auto(GStrv) files = retrieve_portal_files(payload);

    g_autoptr(FlValue) paths = fl_value_new_list();
    for (gchar **file = files; file != nullptr && *file != nullptr; file++) {
      // Filesystem paths are byte strings, not necessarily UTF-8. Passing an
      // invalid one through makes the standard codec throw on the Dart side,
      // which would discard the whole drop instead of a single file.
      if (!g_utf8_validate(*file, -1, nullptr)) {
        g_warning("desktop_drop: skipping path that is not valid UTF-8");
        continue;
      }
      fl_value_append_take(paths, fl_value_new_string(*file));
    }
    fl_value_append(args, paths);
    fl_value_append_take(args, fl_value_new_float_list(point, 2));
    fl_value_append_take(args, fl_value_new_string(payload));
  } else {
    fl_value_append_take(args, fl_value_new_string(payload));
    fl_value_append_take(args, fl_value_new_float_list(point, 2));
  }

  fl_method_channel_invoke_method(channel, method_name, args,
                                  nullptr, nullptr, nullptr);
}

// "drag-motion" returns gboolean. This is the only handler on the signal, so
// its return value is what GTK sees. TRUE means the view accepts the drop.
gboolean on_drag_motion(GtkWidget *widget, GdkDragContext *drag_context,
                        gint x, gint y, guint time, gpointer user_data) {
  if (ignoreNext) {
    ignoreNext = FALSE;
    return TRUE;
  }

  auto *channel = static_cast<FlMethodChannel *>(user_data);
  double point[] = {double(x), double(y)};
  g_autoptr(FlValue) args = fl_value_new_float_list(point, 2);
  fl_method_channel_invoke_method(channel, "updated", args,
                                  nullptr, nullptr, nullptr);
  return TRUE;
}

void on_drag_leave(GtkWidget *widget, GdkDragContext *drag_context, guint time, gpointer user_data) {
  auto *channel = static_cast<FlMethodChannel *>(user_data);
  fl_method_channel_invoke_method(channel, "exited", nullptr,
                                  nullptr, nullptr, nullptr);
}

// Called when a method call is received from Flutter.
static void desktop_drop_plugin_handle_method_call(
    DesktopDropPlugin *self,
    FlMethodCall *method_call) {
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

static void desktop_drop_plugin_dispose(GObject *object) {
  G_OBJECT_CLASS(desktop_drop_plugin_parent_class)->dispose(object);
}

static void desktop_drop_plugin_class_init(DesktopDropPluginClass *klass) {
  G_OBJECT_CLASS(klass)->dispose = desktop_drop_plugin_dispose;
}

static void desktop_drop_plugin_init(DesktopDropPlugin *self) {
  const char * desktopEnv = getenv("XDG_CURRENT_DESKTOP");
  if (desktopEnv) {
    const char * lowercaseDesktopEnv = g_ascii_strdown(desktopEnv, -1);

    if (strcmp(lowercaseDesktopEnv, "kde") == 0 || strcmp(lowercaseDesktopEnv, "plasma") == 0) {
        isKDE = TRUE;
    }
  }
}

static gboolean on_focus_in_event(GtkWidget *widget, GdkEventFocus *event, gpointer user_data) {
  if (isKDE) {
    ignoreNext = TRUE;
  }
  return FALSE;
}

static void method_call_cb(FlMethodChannel *channel, FlMethodCall *method_call,
                           gpointer user_data) {
  DesktopDropPlugin *plugin = DESKTOP_DROP_PLUGIN(user_data);
  desktop_drop_plugin_handle_method_call(plugin, method_call);
}

void desktop_drop_plugin_register_with_registrar(FlPluginRegistrar *registrar) {
  DesktopDropPlugin *plugin = DESKTOP_DROP_PLUGIN(
      g_object_new(desktop_drop_plugin_get_type(), nullptr));

  auto *fl_view = fl_plugin_registrar_get_view(registrar);
  // GTK matches in destination list order, so register by descending
  // preference: the portal transfer when it is reachable, then text/uri-list,
  // then STRING as a last resort for sources that only export plain text.
  GtkTargetEntry portal_entry = {
      const_cast<gchar *>("application/vnd.portal.filetransfer"),
      GTK_TARGET_OTHER_APP, 0};
  gboolean use_portal = file_transfer_portal_available();
  gtk_drag_dest_set(GTK_WIDGET(fl_view), GTK_DEST_DEFAULT_ALL,
                    use_portal ? &portal_entry : nullptr, use_portal ? 1 : 0,
                    GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(fl_view));

  // gtk_target_list_add appends, unlike gtk_target_list_add_table which
  // prepends the whole table, so STRING ends up last.
  gtk_target_list_add(gtk_drag_dest_get_target_list(GTK_WIDGET(fl_view)),
                      gdk_atom_intern_static_string("STRING"),
                      GTK_TARGET_OTHER_APP, 0);

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel *channel =
      fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                            "desktop_drop",
                            FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_cb,
                                            g_object_ref(plugin),
                                            g_object_unref);

  g_signal_connect(fl_view, "drag-motion",
                   G_CALLBACK(on_drag_motion), channel);
  g_signal_connect(GTK_WIDGET(fl_view), "drag-data-received",
                   G_CALLBACK(on_drag_data_received), channel);
  g_signal_connect(GTK_WIDGET(fl_view), "drag-leave",
                   G_CALLBACK(on_drag_leave), channel);
  g_signal_connect(fl_view, "focus-in-event",
                   G_CALLBACK(on_focus_in_event), nullptr);

  g_object_unref(plugin);
}
