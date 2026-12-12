#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>
#include <X11/extensions/Xcomposite.h>
#include <X11/extensions/Xrender.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static int ignore_error(Display *display, XErrorEvent *event) {
    (void)display;
    (void)event;
    return 0;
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

int main(int argc, char **argv) {
    if (argc != 8) return 1;
    Display *display = XOpenDisplay(NULL);
    if (!display) return 1;
    int event, error, major, minor;
    if (!XCompositeQueryExtension(display, &event, &error) ||
        !XCompositeQueryVersion(display, &major, &minor) ||
        !XRenderQueryExtension(display, &event, &error)) return 1;
    XSetErrorHandler(ignore_error);
    int screen = DefaultScreen(display);
    Window root = RootWindow(display, screen);
    Window recorder = strtoul(argv[1], NULL, 10);
    int x = atoi(argv[2]), y = atoi(argv[3]), w = atoi(argv[4]), h = atoi(argv[5]);
    int width = atoi(argv[6]), height = atoi(argv[7]);
    if (width <= 0 || height <= 0 || w <= 0 || h <= 0 || width > 1920 || height > 1920) return 1;
    XCompositeRedirectSubwindows(display, root, CompositeRedirectAutomatic);
    XRenderPictFormat *format = XRenderFindVisualFormat(display, DefaultVisual(display, screen));
    Pixmap canvas = XCreatePixmap(display, root, width, height, DefaultDepth(display, screen));
    Picture destination = XRenderCreatePicture(display, canvas, format, 0, NULL);
    XRenderColor background = {0x2020, 0x2626, 0x2e2e, 0xffff};
    double sx = (double)width / w, sy = (double)height / h;
    XTransform transform = {{{XDoubleToFixed(1 / sx), 0, 0},
                             {0, XDoubleToFixed(1 / sy), 0},
                             {0, 0, XDoubleToFixed(1)}}};
    struct timespec delay = {0, 65000000};
    while (1) {
        Window parent, result, *windows;
        unsigned count;
        Window excluded = top_level(display, root, recorder);
        if (!excluded || !XQueryTree(display, root, &result, &parent, &windows, &count)) break;
        XRenderFillRectangle(display, PictOpSrc, destination, &background, 0, 0, width, height);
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
            XRenderSetPictureFilter(display, source, FilterBilinear, NULL, 0);
            XRenderComposite(display, PictOpOver, source, None, destination, 0, 0, 0, 0,
                             (attrs.x-x)*sx, (attrs.y-y)*sy, attrs.width*sx, attrs.height*sy);
            XRenderFreePicture(display, source);
            XFreePixmap(display, pixels);
        }
        if (windows) XFree(windows);
        XImage *image = XGetImage(display, canvas, 0, 0, width, height, AllPlanes, ZPixmap);
        if (!image || image->bits_per_pixel != 32 || image->bytes_per_line != width*4) break;
        size_t bytes = (size_t)height * image->bytes_per_line;
        if (fwrite(image->data, 1, bytes, stdout) != bytes || fflush(stdout)) break;
        XDestroyImage(image);
        nanosleep(&delay, NULL);
    }
    XCloseDisplay(display);
    return 1;
}
