import os
import subprocess
import sys

from Xlib import X, Xatom, display


def run():
    connection = display.Display()
    root = connection.screen().root

    def panel(*, name, color, width, height):
        window = root.create_window(
            535,
            110,
            width,
            height,
            0,
            connection.screen().root_depth,
            X.InputOutput,
            X.CopyFromParent,
            background_pixel=color,
        )
        window.set_wm_name(name)
        window.change_property(connection.intern_atom("_NET_WM_PID"), Xatom.CARDINAL, 32, [os.getpid()])
        window.map()
        return window

    try:
        first = panel(name="BlitzRecorder capture check", color=0x1AA975, width=640, height=360)
        second = panel(name="BlitzRecorder second check", color=0x141AEC, width=240, height=320)
        root.change_property(
            connection.intern_atom("_NET_CLIENT_LIST_STACKING"), Xatom.WINDOW, 32, [first.id, second.id]
        )
        root.change_property(connection.intern_atom("_NET_ACTIVE_WINDOW"), Xatom.WINDOW, 32, [second.id])
        connection.sync()
        return subprocess.run(sys.argv[1:], env=dict(os.environ, BR_WINDOW_PAIR="1")).returncode
    finally:
        connection.close()


if __name__ == "__main__":
    if os.environ.get("BR_XVFB_TEST") != "1":
        raise RuntimeError("Run on a private Xvfb desktop.")
    sys.exit(run())
