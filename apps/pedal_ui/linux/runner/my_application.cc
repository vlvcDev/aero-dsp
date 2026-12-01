#include "my_application.h"

#include <dlfcn.h>
#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* window_chrome_channel;

  // The window's size (and, on X11, position) as last seen, saved to
  // ~/.config/aero-dsp/window.ini shortly after it changes.
  gboolean reset_window;
  guint save_source;
  gint width;
  gint height;
  gboolean have_position;
  gint x;
  gint y;
  gboolean maximized;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static gboolean get_pointer_position(GtkWindow* window, gint* x, gint* y) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkSeat* seat = gdk_display_get_default_seat(display);
  if (seat == nullptr) {
    return FALSE;
  }

  GdkDevice* pointer = gdk_seat_get_pointer(seat);
  if (pointer == nullptr) {
    return FALSE;
  }

  gdk_device_get_position(pointer, nullptr, x, y);
  return TRUE;
}

static GdkWindowEdge resize_edge_from_name(const gchar* name) {
  if (g_strcmp0(name, "north") == 0) return GDK_WINDOW_EDGE_NORTH;
  if (g_strcmp0(name, "south") == 0) return GDK_WINDOW_EDGE_SOUTH;
  if (g_strcmp0(name, "west") == 0) return GDK_WINDOW_EDGE_WEST;
  if (g_strcmp0(name, "east") == 0) return GDK_WINDOW_EDGE_EAST;
  if (g_strcmp0(name, "northWest") == 0) return GDK_WINDOW_EDGE_NORTH_WEST;
  if (g_strcmp0(name, "northEast") == 0) return GDK_WINDOW_EDGE_NORTH_EAST;
  if (g_strcmp0(name, "southWest") == 0) return GDK_WINDOW_EDGE_SOUTH_WEST;
  return GDK_WINDOW_EDGE_SOUTH_EAST;
}

// ---- Remembering the window --------------------------------------------
//
// The size (and maximized state) is restored at launch, always shrunk to
// fit the screen. Wayland compositors place windows themselves, so the
// position is only remembered on X11, and only restored while enough of
// the window would be on screen to grab. `--reset-window` (or
// AERO_RESET_WINDOW=1) at launch, or "Reset window size" in the app,
// forgets it all.

static const gint kDefaultWidth = 1310;
static const gint kDefaultHeight = 750;
static const gint kMinWidth = 480;
static const gint kMinHeight = 320;

static gchar* window_state_path() {
  return g_build_filename(g_get_user_config_dir(), "aero-dsp", "window.ini",
                          nullptr);
}

static gboolean on_x11(GtkWindow* window) {
#ifdef GDK_WINDOWING_X11
  return GDK_IS_X11_DISPLAY(gtk_widget_get_display(GTK_WIDGET(window)));
#else
  return FALSE;
#endif
}

// The usable area of the screen the window is on. Before it is shown
// nobody knows which screen that will be (Wayland names no primary one),
// so use the largest: the first screen may well be a small touch strip.
static GdkRectangle work_area(GtkWindow* window) {
  GdkRectangle area = {0, 0, kDefaultWidth, kDefaultHeight};
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  GdkMonitor* monitor =
      gdk_window != nullptr
          ? gdk_display_get_monitor_at_window(display, gdk_window)
          : nullptr;
  if (monitor != nullptr) {
    gdk_monitor_get_workarea(monitor, &area);
    return area;
  }
  gint largest = 0;
  for (gint i = 0; i < gdk_display_get_n_monitors(display); i++) {
    GdkRectangle candidate;
    gdk_monitor_get_workarea(gdk_display_get_monitor(display, i), &candidate);
    if (candidate.width * candidate.height > largest) {
      largest = candidate.width * candidate.height;
      area = candidate;
    }
  }
  return area;
}

// The default size, shrunk to fit [area].
static void default_size(GdkRectangle area, gint* width, gint* height) {
  *width = MAX(kMinWidth, MIN(kDefaultWidth, area.width));
  *height = MAX(kMinHeight, MIN(kDefaultHeight, area.height));
}

static void save_window(MyApplication* self) {
  g_autoptr(GKeyFile) file = g_key_file_new();
  g_key_file_set_integer(file, "window", "width", self->width);
  g_key_file_set_integer(file, "window", "height", self->height);
  g_key_file_set_boolean(file, "window", "maximized", self->maximized);
  if (self->have_position) {
    g_key_file_set_integer(file, "window", "x", self->x);
    g_key_file_set_integer(file, "window", "y", self->y);
  }
  g_autofree gchar* path = window_state_path();
  g_autofree gchar* folder = g_path_get_dirname(path);
  g_mkdir_with_parents(folder, 0700);
  g_autoptr(GError) error = nullptr;
  if (!g_key_file_save_to_file(file, path, &error)) {
    g_warning("Could not remember the window size: %s", error->message);
  }
}

static gboolean save_window_later_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->save_source = 0;
  save_window(self);
  return G_SOURCE_REMOVE;
}

static void save_window_later(MyApplication* self) {
  if (self->save_source != 0) g_source_remove(self->save_source);
  self->save_source = g_timeout_add(600, save_window_later_cb, self);
}

static gboolean on_configure(GtkWidget* widget, GdkEventConfigure* event,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  GdkWindow* gdk_window = gtk_widget_get_window(widget);
  // A maximized window's size isn't the one to come back to.
  if (gdk_window != nullptr &&
      (gdk_window_get_state(gdk_window) & GDK_WINDOW_STATE_MAXIMIZED)) {
    return FALSE;
  }
  gtk_window_get_size(self->window, &self->width, &self->height);
  if (on_x11(self->window)) {
    gtk_window_get_position(self->window, &self->x, &self->y);
    self->have_position = TRUE;
  }
  save_window_later(self);
  return FALSE;
}

static gboolean on_window_state(GtkWidget* widget,
                                GdkEventWindowState* event,
                                gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  gboolean maximized =
      (event->new_window_state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  if (maximized != self->maximized) {
    self->maximized = maximized;
    save_window_later(self);
  }
  return FALSE;
}

// Sizes (and on X11 places) the window as it was last time, before it is
// first shown.
static void restore_window(MyApplication* self) {
  GtkWindow* window = self->window;
  GdkRectangle area = work_area(window);
  default_size(area, &self->width, &self->height);
  g_autofree gchar* path = window_state_path();
  g_autoptr(GKeyFile) file = g_key_file_new();
  if (self->reset_window) {
    g_remove(path);
  } else if (g_key_file_load_from_file(file, path, G_KEY_FILE_NONE, nullptr)) {
    gint width = g_key_file_get_integer(file, "window", "width", nullptr);
    gint height = g_key_file_get_integer(file, "window", "height", nullptr);
    if (width > 0 && height > 0) {
      // Too big for this screen (saved on a larger one): three quarters of
      // it, so it sits inside with room to grab. (GNOME maximizes any new
      // window over about 80% of the screen.) Never too small to use.
      if (width > area.width) width = area.width * 3 / 4;
      if (height > area.height) height = area.height * 3 / 4;
      self->width = MAX(kMinWidth, width);
      self->height = MAX(kMinHeight, height);
    }
    self->maximized =
        g_key_file_get_boolean(file, "window", "maximized", nullptr);
    if (g_key_file_has_key(file, "window", "x", nullptr) &&
        g_key_file_has_key(file, "window", "y", nullptr)) {
      self->x = g_key_file_get_integer(file, "window", "x", nullptr);
      self->y = g_key_file_get_integer(file, "window", "y", nullptr);
      self->have_position = TRUE;
    }
  }
  gtk_window_set_default_size(window, self->width, self->height);
  // Only go back to a remembered spot while the header can still be
  // grabbed there; otherwise start centred.
  const gint grab = 120;
  gboolean reachable =
      self->have_position && self->x + self->width - grab >= area.x &&
      self->x + grab <= area.x + area.width && self->y >= area.y - 8 &&
      self->y + grab <= area.y + area.height;
  if (reachable && on_x11(window)) {
    gtk_window_move(window, self->x, self->y);
  } else {
    gtk_window_set_position(window, GTK_WIN_POS_CENTER);
  }
  if (self->maximized) gtk_window_maximize(window);
}

// "Reset window size": back to the default size, centred, and forgotten.
static void reset_window(MyApplication* self) {
  GtkWindow* window = self->window;
  gtk_window_unmaximize(window);
  GdkRectangle area = work_area(window);
  gint width = 0;
  gint height = 0;
  default_size(area, &width, &height);
  gtk_window_resize(window, width, height);
  if (on_x11(window)) {
    gtk_window_move(window, area.x + (area.width - width) / 2,
                    area.y + (area.height - height) / 2);
  }
  self->width = width;
  self->height = height;
  self->maximized = FALSE;
  self->have_position = FALSE;
  if (self->save_source != 0) {
    g_source_remove(self->save_source);
    self->save_source = 0;
  }
  g_autofree gchar* path = window_state_path();
  g_remove(path);
}

// Handles the borderless window gestures requested by Flutter's custom
// chrome: drag the header to move, or drag any outer edge/corner to resize.
static void window_chrome_method_call_cb(FlMethodChannel* channel,
                                         FlMethodCall* method_call,
                                         gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  gint x = 0;
  gint y = 0;

  if (g_strcmp0(method, "beginMove") == 0 &&
      get_pointer_position(self->window, &x, &y)) {
    gtk_window_begin_move_drag(self->window, 1, x, y, GDK_CURRENT_TIME);
  } else if (g_strcmp0(method, "beginResize") == 0 &&
             get_pointer_position(self->window, &x, &y)) {
    FlValue* args = fl_method_call_get_args(method_call);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      gtk_window_begin_resize_drag(self->window,
                                   resize_edge_from_name(fl_value_get_string(args)),
                                   1, x, y, GDK_CURRENT_TIME);
    }
  } else if (g_strcmp0(method, "resetWindow") == 0) {
    reset_window(self);
  } else if (g_strcmp0(method, "beginMove") != 0 &&
             g_strcmp0(method, "beginResize") != 0) {
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    g_autoptr(GError) error = nullptr;
    fl_method_call_respond(method_call, response, &error);
    return;
  }

  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to respond to window chrome request: %s", error->message);
  }
}

// Intel GPU measurements favor GPU-accelerated Skia for this interface.
// Resolve the optional API at runtime so older Flutter SDKs still build/run.
static void configure_renderer(FlDartProject* project) {
  const gchar* requested = g_getenv("AERO_UI_RENDERER");
  if (g_strcmp0(requested, "auto") == 0) {
    g_message("AERO renderer: Flutter default");
    return;
  }

  gboolean enable_impeller = g_strcmp0(requested, "impeller") == 0;
  if (requested != nullptr && *requested != '\0' && !enable_impeller &&
      g_strcmp0(requested, "skia") != 0) {
    g_warning("Unknown AERO_UI_RENDERER; using GPU Skia "
              "(expected skia, impeller, or auto)");
  }

  using SetEnableImpeller = void (*)(FlDartProject*, gboolean);
  auto set_enable_impeller = reinterpret_cast<SetEnableImpeller>(
      dlsym(RTLD_DEFAULT, "fl_dart_project_set_enable_impeller"));
  if (set_enable_impeller == nullptr) {
    g_message("AERO renderer: Flutter default (selection API unavailable)");
    return;
  }

  set_enable_impeller(project, enable_impeller);
  g_message("AERO renderer: %s", enable_impeller ? "Impeller" : "GPU Skia");
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;

  // Use an alpha-capable surface before GTK realizes the window. Combined
  // with Flutter's transparent backing color below, this lets the rounded
  // Dart chrome reveal the desktop at its four corners instead of black.
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(window));
  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(screen);
  if (rgba_visual != nullptr) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }

  // AERO>>DSP owns its full window chrome. This removes GNOME's header bar
  // and X11's traditional title bar so Flutter can supply the matching
  // blue-chrome controls inside the app itself.
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_title(window, "AERO>>DSP");

  restore_window(self);
  g_signal_connect(window, "configure-event", G_CALLBACK(on_configure), self);
  g_signal_connect(window, "window-state-event", G_CALLBACK(on_window_state),
                   self);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  configure_renderer(project);
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // The Flutter view must not refill the alpha-capable GTK surface behind the
  // rounded Dart chrome. A transparent view background preserves the desktop
  // at the clipped corners.
  gdk_rgba_parse(&background_color, "#00000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_chrome_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "aero_dsp/window_chrome", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_chrome_channel,
                                            window_chrome_method_call_cb, self,
                                            nullptr);

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name, and take
  // --reset-window for ourselves.
  g_autoptr(GPtrArray) args = g_ptr_array_new();
  for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
    if (g_strcmp0(*arg, "--reset-window") == 0) {
      self->reset_window = TRUE;
    } else {
      g_ptr_array_add(args, g_strdup(*arg));
    }
  }
  g_ptr_array_add(args, nullptr);
  self->dart_entrypoint_arguments =
      reinterpret_cast<gchar**>(g_ptr_array_free(g_steal_pointer(&args), FALSE));
  if (g_strcmp0(g_getenv("AERO_RESET_WINDOW"), "1") == 0) {
    self->reset_window = TRUE;
  }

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
  MyApplication* self = MY_APPLICATION(application);
  // A resize just before quitting is still waiting to be saved.
  if (self->save_source != 0) {
    g_source_remove(self->save_source);
    self->save_source = 0;
    save_window(self);
  }

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&self->window_chrome_channel);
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

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
