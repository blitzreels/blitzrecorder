import os
import subprocess
import uuid

BUS = "org.freedesktop.portal.Desktop"
PATH = "/org/freedesktop/portal/desktop"
CAST = "org.freedesktop.portal.ScreenCast"


class ScreenCast:
    def __init__(self):
        from gi.repository import Gio, GLib

        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.session = None
        self.context = GLib.MainContext.new()
        self.context.push_thread_default()
        try:
            created = self.request(
                method="CreateSession",
                signature="(a{sv})",
                args=(),
                options={"session_handle_token": GLib.Variant("s", "br" + uuid.uuid4().hex)},
            )
            self.session = created["session_handle"]
            self.request(
                method="SelectSources",
                signature="(oa{sv})",
                args=(self.session,),
                options={
                    "types": GLib.Variant("u", 3),
                    "multiple": GLib.Variant("b", False),
                    "cursor_mode": GLib.Variant("u", 2),
                },
            )
            result = self.request(method="Start", signature="(osa{sv})", args=(self.session, ""), options={})
            self.node, properties = result["streams"][0]
            self.size = properties.get("size")
        except Exception:
            self.close()
            raise
        finally:
            self.context.pop_thread_default()

    def request(self, *, method, signature, args, options):
        from gi.repository import Gio, GLib

        token = "br" + uuid.uuid4().hex
        sender = self.bus.get_unique_name()[1:].replace(".", "_")
        path = f"{PATH}/request/{sender}/{token}"
        loop = GLib.MainLoop.new(self.context, False)
        result = []

        def receive(connection, sender_name, object_path, interface, signal, parameters):
            result.append(parameters.unpack())
            loop.quit()

        def timeout(*args):
            loop.quit()
            return False

        subscription = self.bus.signal_subscribe(
            BUS, "org.freedesktop.portal.Request", "Response", path, None, Gio.DBusSignalFlags.NONE, receive
        )
        timer = GLib.timeout_source_new_seconds(90)
        timer.set_callback(timeout)
        timer.attach(self.context)
        try:
            params = GLib.Variant(signature, (*args, {**options, "handle_token": GLib.Variant("s", token)}))
            self.bus.call_sync(BUS, PATH, CAST, method, params, None, Gio.DBusCallFlags.NONE, 15000)
            loop.run()
            if not result or result[0][0]:
                raise RuntimeError("Screen sharing was canceled or unavailable. Choose a screen again.")
            return result[0][1]
        finally:
            timer.destroy()
            self.bus.signal_unsubscribe(subscription)

    def stream(self, fps):
        from gi.repository import Gio, GLib

        params = GLib.Variant("(oa{sv})", (self.session, {}))
        result, handles = self.bus.call_with_unix_fd_list_sync(
            BUS, PATH, CAST, "OpenPipeWireRemote", params, None, Gio.DBusCallFlags.NONE, 15000, None
        )
        fd = handles.get(result.unpack()[0])
        try:
            return subprocess.Popen(
                [
                    "gst-launch-1.0",
                    "-e",
                    "-q",
                    "pipewiresrc",
                    f"fd={fd}",
                    f"path={self.node}",
                    "do-timestamp=true",
                    "keepalive-time=100",
                    "!",
                    "videoconvert",
                    "!",
                    "videorate",
                    "!",
                    f"video/x-raw,format=I420,framerate={fps}/1",
                    "!",
                    "y4menc",
                    "!",
                    "fdsink",
                    "fd=1",
                ],
                stdout=subprocess.PIPE,
                pass_fds=(fd,),
            )
        finally:
            os.close(fd)

    def close(self):
        from gi.repository import Gio, GLib

        if self.session:
            try:
                self.bus.call_sync(
                    BUS,
                    self.session,
                    "org.freedesktop.portal.Session",
                    "Close",
                    None,
                    None,
                    Gio.DBusCallFlags.NONE,
                    2000,
                )
            except GLib.Error:
                pass
            self.session = None
