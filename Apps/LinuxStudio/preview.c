#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>
#include <X11/extensions/Xcomposite.h>
#include <X11/extensions/Xrender.h>
#include <X11/extensions/XShm.h>
#include <sys/ipc.h>
#include <sys/prctl.h>
#include <unistd.h>
#include <signal.h>
#include <string.h>
#include <sys/shm.h>
#include <stdio.h>
#include <stdint.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <time.h>

static int last_error;

static int ignore_error(Display *display, XErrorEvent *event) {
    (void)display;
    last_error = event->error_code;
    return 0;
}

static int64_t instant(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (int64_t)time.tv_sec * 1000000000 + time.tv_nsec;
}

struct Frame {
    XImage *image;
    XShmSegmentInfo segment;
};

static void prepare_frame(Display *display, struct Frame *frame, int width, int height) {
    if (!XShmQueryExtension(display)) return;
    XShmSegmentInfo *segment = &frame->segment;
    XImage *image = XShmCreateImage(display, DefaultVisual(display, DefaultScreen(display)),
        DefaultDepth(display, DefaultScreen(display)), ZPixmap, NULL, segment, width, height);
    if (!image) return;
    segment->shmid = shmget(IPC_PRIVATE, (size_t)height * image->bytes_per_line, IPC_CREAT | 0600);
    if (segment->shmid >= 0) {
        segment->shmaddr = shmat(segment->shmid, NULL, 0);
        if (segment->shmaddr != (char *)-1) {
            image->data = segment->shmaddr;
            segment->readOnly = False;
            XSync(display, False);
            last_error = 0;
            int sent = XShmAttach(display, segment);
            XSync(display, False);
            if (sent && !last_error) frame->image = image;
            else shmdt(segment->shmaddr);
        }
        shmctl(segment->shmid, IPC_RMID, NULL);
    }
    if (!frame->image) {
        image->data = NULL;
        XDestroyImage(image);
    }
}

static Window top_level(Display *display, Window root, Window child) {
    Window parent, returned, *children;
    unsigned count;
    while (child && child != root) {
        if (!XQueryTree(display, child, &returned, &parent, &children, &count))
            return None;
        if (children) XFree(children);
        if (parent == root) return child;
        child = parent;
    }
    return None;
}

static Pixmap wallpaper(Display *display, Window root) {
    Atom type;
    int format;
    unsigned long count, remaining;
    unsigned char *data = NULL;
    Atom name = XInternAtom(display, "_XROOTPMAP_ID", True);
    if (!name) return None;
    XGetWindowProperty(display, root, name, 0, 1, False, XA_PIXMAP,
                       &type, &format, &count, &remaining, &data);
    Pixmap result = data && count == 1 && format == 32 ? *(Pixmap *)data : None;
    if (data) XFree(data);
    return result;
}

struct WindowCanvas {
    Display *display;
    Picture destination;
    Window window;
    int width;
    int height;
};

static int draw_window(struct WindowCanvas *view, Window window) {
    Display *display = view->display;
    XWindowAttributes attrs;
    if (!window || !XGetWindowAttributes(display, window, &attrs) || attrs.class != InputOutput ||
        attrs.map_state != IsViewable || attrs.width < 2 || attrs.height < 2 || window == attrs.root) return 0;
    XRenderPictFormat *visual = XRenderFindVisualFormat(display, attrs.visual);
    if (!visual) return 0;
    last_error = 0;
    if (window != view->window) {
        XSelectInput(display, window, StructureNotifyMask);
        XCompositeRedirectWindow(display, window, CompositeRedirectAutomatic);
    }
    Pixmap pixels = XCompositeNameWindowPixmap(display, window);
    Picture source = XRenderCreatePicture(display, pixels, visual, 0, NULL);
    double sx = (double)view->width / attrs.width;
    double sy = (double)view->height / attrs.height;
    double scale = sx < sy ? sx : sy;
    int width = (int)(attrs.width * scale + 0.5), height = (int)(attrs.height * scale + 0.5);
    XTransform transform = {{{XDoubleToFixed(1 / scale), 0, 0},
                             {0, XDoubleToFixed(1 / scale), 0},
                             {0, 0, XDoubleToFixed(1)}}};
    XRenderSetPictureTransform(display, source, &transform);
    if (scale != 1) XRenderSetPictureFilter(display, source, FilterBilinear, NULL, 0);
    XRenderComposite(display, PictOpOver, source, None, view->destination, 0, 0, 0, 0,
                     (view->width-width)/2, (view->height-height)/2, width, height);
    XRenderFreePicture(display, source);
    XFreePixmap(display, pixels);
    XSync(display, False);
    if (window != view->window) {
        Window release = last_error ? window : view->window;
        if (!last_error) view->window = window;
        if (release) {
            XCompositeUnredirectWindow(display, release, CompositeRedirectAutomatic);
            XSelectInput(display, release, NoEventMask);
        }
    }
    return view->window == window && !last_error;
}

static int sample_window(struct WindowCanvas *view, Window first, int watch) {
    if (first) return draw_window(view, first);
    while (XPending(view->display)) {
        XEvent event;
        XNextEvent(view->display, &event);
        if (event.type == DestroyNotify && event.xdestroywindow.window == view->window) view->window = None;
    }
    if (watch) {
        uint32_t target;
        ssize_t length = read(STDIN_FILENO, &target, sizeof(target));
        if (length == sizeof(target)) {
            unsigned char accepted = draw_window(view, (Window)target) ? 1 : 0;
            if (write(STDERR_FILENO, &accepted, 1) != 1) return 0;
            if (accepted) return 1;
        } else if (length != -1 || (errno != EAGAIN && errno != EINTR)) {
            return 0;
        }
    }
    draw_window(view, view->window);
    return 1;
}

int main(int argc, char **argv) {
    if (argc >= 4 && !strcmp(argv[1], "--record")) {
        const long owner = strtol(argv[2], NULL, 10);
        if (owner <= 1 || prctl(PR_SET_PDEATHSIG, SIGINT) < 0 || getppid() != owner) return 1;
        argv[2] = "ffmpeg";
        execvp(argv[2], argv + 2);
        return 1;
    }
    if (argc != 9) return 1;
    Display *display = XOpenDisplay(NULL);
    if (!display) return 1;
    int event, error, major, minor;
    if (!XCompositeQueryExtension(display, &event, &error) ||
        !XCompositeQueryVersion(display, &major, &minor) ||
        !XRenderQueryExtension(display, &event, &error)) return 1;
    XSetErrorHandler(ignore_error);
    int screen = DefaultScreen(display);
    Window root = RootWindow(display, screen);
    int watch = !strncmp(argv[1], "watch:", 6);
    int single = watch || !strncmp(argv[1], "view:", 5);
    Window first = single ? strtoul(strchr(argv[1], ':') + 1, NULL, 10) : None;
    if (single && (!first || first == root)) return 1;
    if (watch && fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) < 0) return 1;
    Window recorder = strtoul(argv[1], NULL, 10);
    int x = atoi(argv[2]), y = atoi(argv[3]), w = atoi(argv[4]), h = atoi(argv[5]);
    int width = atoi(argv[6]), height = atoi(argv[7]);
    int fps = atoi(argv[8]);
    if (width <= 0 || height <= 0 || w <= 0 || h <= 0 || width > 8192 || height > 8192 ||
        (int64_t)width * height > 35389440 || fps <= 0 || fps > 60) return 1;
    if (!single) XCompositeRedirectSubwindows(display, root, CompositeRedirectAutomatic);
    XRenderPictFormat *format = XRenderFindVisualFormat(display, DefaultVisual(display, screen));
    Pixmap canvas = XCreatePixmap(display, root, width, height, DefaultDepth(display, screen));
    Picture destination = XRenderCreatePicture(display, canvas, format, 0, NULL);
    XRenderColor background = {0x2020, 0x2626, 0x2e2e, 0xffff};
    double sx = (double)width / w, sy = (double)height / h;
    XTransform transform = {{{XDoubleToFixed(1 / sx), 0, 0},
                             {0, XDoubleToFixed(1 / sy), 0},
                             {0, 0, XDoubleToFixed(1)}}};
    struct WindowCanvas view = {display, destination, None, width, height};
    struct Frame frame = {0};
    prepare_frame(display, &frame, width, height);
    const int64_t tick = 1000000000 / fps;
    int64_t deadline = instant();
    while (1) {
        XRenderFillRectangle(display, PictOpSrc, destination, &background, 0, 0, width, height);
        if (single) {
            if (!sample_window(&view, first, watch)) break;
            first = None;
        } else {
            Window parent, result, *windows;
            unsigned count;
            Window excluded = top_level(display, root, recorder);
            if (!excluded || !XQueryTree(display, root, &result, &parent, &windows, &count)) break;
            Pixmap back = wallpaper(display, root);
            if (back) {
                Picture source = XRenderCreatePicture(display, back, format, 0, NULL);
                XRenderSetPictureTransform(display, source, &transform);
                XRenderComposite(display, PictOpSrc, source, None, destination, x*sx, y*sy, 0, 0,
                                 0, 0, width, height);
                XRenderFreePicture(display, source);
            }
            for (unsigned i = 0; i < count; ++i) {
                Window window = windows[i];
                XWindowAttributes attrs;
                if (window == excluded || !XGetWindowAttributes(display, window, &attrs) ||
                    attrs.class != InputOutput || attrs.map_state != IsViewable ||
                    attrs.x >= x+w || attrs.y >= y+h || attrs.x+attrs.width <= x || attrs.y+attrs.height <= y)
                    continue;
                XRenderPictFormat *visual = XRenderFindVisualFormat(display, attrs.visual);
                if (!visual) continue;
                Pixmap pixels = XCompositeNameWindowPixmap(display, window);
                Picture source = XRenderCreatePicture(display, pixels, visual, 0, NULL);
                XRenderSetPictureTransform(display, source, &transform);
                if (width != w || height != h) XRenderSetPictureFilter(display, source, FilterBilinear, NULL, 0);
                XRenderComposite(display, PictOpOver, source, None, destination, 0, 0, 0, 0,
                                 (attrs.x-x)*sx, (attrs.y-y)*sy, attrs.width*sx, attrs.height*sy);
                XRenderFreePicture(display, source);
                XFreePixmap(display, pixels);
            }
            if (windows) XFree(windows);
        }
        XImage *image = frame.image;
        if (image) {
            if (!XShmGetImage(display, canvas, image, 0, 0, AllPlanes)) break;
        } else {
            image = XGetImage(display, canvas, 0, 0, width, height, AllPlanes, ZPixmap);
        }
        if (!image || image->bits_per_pixel != 32 || image->bytes_per_line != width*4) break;
        size_t bytes = (size_t)height * image->bytes_per_line;
        if (fwrite(image->data, 1, bytes, stdout) != bytes || fflush(stdout)) break;
        if (!frame.image) XDestroyImage(image);
        deadline += tick;
        int64_t now = instant();
        if (deadline < now - tick) deadline = now;
        struct timespec wake = {deadline / 1000000000, deadline % 1000000000};
        while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &wake, NULL) == EINTR) {}
    }
    if (frame.image) {
        XShmDetach(display, &frame.segment);
        XSync(display, False);
        shmdt(frame.segment.shmaddr);
        frame.image->data = NULL;
        XDestroyImage(frame.image);
    }
    XCloseDisplay(display);
    return 1;
}
