#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#include <stdlib.h>

#include "flutter/generated_plugin_registrant.h"

constexpr int kMinimumWindowWidth = 450;
constexpr int kMinimumWindowHeight = 600;
constexpr char kApplicationIdPrefix[] = "com.eaststarai.sanad.a";
constexpr char kWindowLifecycleChannelName[] =
    "com.eaststarai.sanad/windowLifecycle";

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlView* view;
  FlMethodChannel* lifecycle_channel;
};

// Derives the GApplication id from the resolved executable path so launches of
// the same binary dedupe through GApplication's D-Bus uniqueness while builds
// from other paths (installed, debug, and worktree Clients) stay independent.
static gchar* my_application_id_for_executable() {
  g_autofree gchar* linked_path = g_file_read_link("/proc/self/exe", nullptr);
  g_autofree gchar* resolved =
      linked_path != nullptr ? realpath(linked_path, nullptr) : nullptr;
  if (resolved == nullptr) {
    return g_strdup(APPLICATION_ID);
  }

  constexpr guint64 kFnvOffsetBasis = 14695981039346656037ULL;
  constexpr guint64 kFnvPrime = 1099511628211ULL;
  guint64 hash = kFnvOffsetBasis;
  for (const gchar* character = resolved; *character != '\0'; character++) {
    hash ^= static_cast<guchar>(*character);
    hash *= kFnvPrime;
  }
  return g_strdup_printf("%s%016" G_GINT64_MODIFIER "x", kApplicationIdPrefix,
                         hash);
}

// Children of the one application window (the Flutter view and its engine)
// are going away; stop forwarding reopen requests to a dead messenger.
static void my_application_window_destroyed(GtkWidget* widget,
                                            MyApplication* self) {
  self->window = nullptr;
  self->view = nullptr;
  g_clear_object(&self->lifecycle_channel);
}

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // A repeated launch forwards its activation to this primary instance over
  // D-Bus. The window already exists (possibly hidden to the tray), so the
  // Dart window owner restores and focuses it; never create a second window,
  // engine, or tray icon.
  if (self->window != nullptr) {
    if (self->lifecycle_channel != nullptr) {
      fl_method_channel_invoke_method(self->lifecycle_channel, "reopenRequested",
                                      nullptr, nullptr, nullptr, nullptr);
    }
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  g_signal_connect(window, "destroy",
                   G_CALLBACK(my_application_window_destroyed), self);

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Sanad");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Sanad");
  }

  gtk_widget_set_size_request(GTK_WIDGET(window), kMinimumWindowWidth,
                              kMinimumWindowHeight);
  gtk_window_set_default_size(window, 1400, 900);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));

  self->window = window;
  self->view = view;
  self->lifecycle_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      kWindowLifecycleChannelName,
      FL_METHOD_CODEC(fl_standard_method_codec_new()));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&self->lifecycle_channel);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);
  // GNOME's top bar labels the focused window with this name; without it the raw
  // application ID (com.eaststarai.sanad) is shown instead of the product name.
  g_set_application_name("Sanad");
  // GtkApplication defaults the program class to the application id, which is
  // now path-scoped; pin the documented desktop identity so WM_CLASS and the
  // Wayland app_id keep matching com.eaststarai.sanad.desktop.
  gdk_set_program_class(APPLICATION_ID);

  g_autofree gchar* application_id = my_application_id_for_executable();
  // Uniqueness comes from GApplication's D-Bus registration instead of the
  // template's non-unique opt-out flag.
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", application_id, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
