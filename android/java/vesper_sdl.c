// Vesper: SDL3 on Android has one window, the game's surface, and Minecraft 26.3 and later open hidden helper
// windows for their OpenGL context beside the main one (one context, made current on each). So every
// SDL_CreateWindow after the first returns the first window (shown, if a later one asks to be), and SDL_DestroyWindow
// destroys it only when the last of them is destroyed. Amethyst's dlsym hook (dlopen_hook.c, where build_engine.py
// adds the call) hands these to the game in place of SDL's own.
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>

#include "log.h"

#define SDL_WINDOW_HIDDEN 0x8ULL

typedef void *(*create_window_t)(const char *, int, int, uint64_t);
typedef void (*destroy_window_t)(void *);
typedef int (*window_t)(void *);
typedef int (*set_title_t)(void *, const char *);

static create_window_t real_create;
static destroy_window_t real_destroy;
static void *sdl;
static void *the_window;
static int refs;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void *vesper_SDL_CreateWindow(const char *title, int w, int h, uint64_t flags) {
    pthread_mutex_lock(&lock);
    void *win = the_window;
    int shared = win != NULL;
    if (!shared) {
        win = real_create(title, w, h, flags);
        the_window = win;
    }
    if (win != NULL) refs++;
    pthread_mutex_unlock(&lock);
    if (shared && !(flags & SDL_WINDOW_HIDDEN)) {
        // The main window, after the hidden ones: the one window, shown and titled as it.
        window_t show = (window_t) dlsym(sdl, "SDL_ShowWindow");
        set_title_t set_title = (set_title_t) dlsym(sdl, "SDL_SetWindowTitle");
        if (show != NULL) show(win);
        if (set_title != NULL && title != NULL) set_title(win, title);
    }
    if (shared) LOGI("Vesper: SDL window \"%s\" shares the game's window (%d)", title ? title : "", refs);
    return win;
}

static void vesper_SDL_DestroyWindow(void *win) {
    int destroy = 1;
    pthread_mutex_lock(&lock);
    if (win != NULL && win == the_window) {
        if (--refs > 0) {
            destroy = 0;
        } else {
            refs = 0;
            the_window = NULL;
        }
    }
    pthread_mutex_unlock(&lock);
    if (destroy) real_destroy(win);
}

// For a symbol looked up in SDL3: Vesper's stand-in, or SDL's own.
void *vesper_sdl_symbol(void *handle, const char *symbol, void *real) {
    if (real == NULL || symbol == NULL) return real;
    if (strcmp(symbol, "SDL_CreateWindow") == 0) {
        sdl = handle;
        real_create = (create_window_t) real;
        return (void *) vesper_SDL_CreateWindow;
    }
    if (strcmp(symbol, "SDL_DestroyWindow") == 0) {
        sdl = handle;
        real_destroy = (destroy_window_t) real;
        return (void *) vesper_SDL_DestroyWindow;
    }
    return real;
}
