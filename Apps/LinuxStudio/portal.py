import os
import subprocess
import uuid

BUS = "org.freedesktop.portal.Desktop"
PATH = "/org/freedesktop/portal/desktop"
CAST = "org.freedesktop.portal.ScreenCast"


SHORTCUTS = "org.freedesktop.portal.GlobalShortcuts"


class PortalSession:
    def __init__(self, interface):
        from gi.repository import Gio, GLib

        self.interface = interface
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.context = GLib.MainContext.new()
        self.session = None
        self.subscriptions = []
        created = self.request(
            method="CreateSession",
            signature="(a{sv})",
            args=(),
            options={"session_handle_token": GLib.Variant("s", "br" + uuid.uuid4().hex)},
        )
        self.session = created["session_handle"]

    def request(self, **args):
        self.context.push_thread_default()
        try:
            return self.wait(**args)
        finally:
            self.context.pop_thread_default()

    def wait(self, *, method, signature, args, options):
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
            self.bus.call_sync(BUS, PATH, self.interface, method, params, None, Gio.DBusCallFlags.NONE, 15000)
            loop.run()
            if not result or result[0][0]:
                if self.interface == SHORTCUTS:
                    raise RuntimeError("Desktop shortcuts were not enabled.")
                raise RuntimeError("Screen sharing was canceled or unavailable. Choose a screen again.")
            return result[0][1]
        finally:
            timer.destroy()
            self.bus.signal_unsubscribe(subscription)

    def close(self):
        from gi.repository import Gio, GLib

        for subscription in self.subscriptions:
            self.bus.signal_unsubscribe(subscription)
        self.subscriptions.clear()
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


class PortalShortcuts(PortalSession):
    actions = {
        "stop": ("Stop recording", "CTRL+SHIFT+r", "stopShortcut"),
        "controls": ("Show or hide recording controls", "CTRL+ALT+h", "toggleControls"),
    }

    @staticmethod
    def available():
        from gi.repository import Gio, GLib

        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION)
            params = GLib.Variant("(ss)", (SHORTCUTS, "version"))
            result = bus.call_sync(
                BUS, PATH, "org.freedesktop.DBus.Properties", "Get", params, None, Gio.DBusCallFlags.NONE, 1500
            )
            return result.unpack()[0] >= 1
        except GLib.Error:
            return False

    def __init__(self, *, send):
        from gi.repository import Gio, GLib

        super().__init__(SHORTCUTS)
        self.send = send
        try:
            shortcuts = [
                (key, {"description": GLib.Variant("s", label), "preferred_trigger": GLib.Variant("s", trigger)})
                for key, (label, trigger, _) in self.actions.items()
            ]
            response = self.request(
                method="BindShortcuts",
                signature="(oa(sa{sv})sa{sv})",
                args=(self.session, shortcuts, ""),
                options={},
            )
            self.keys = self.bindings(response["shortcuts"])
            self.subscriptions.append(
                self.bus.signal_subscribe(BUS, SHORTCUTS, None, PATH, None, Gio.DBusSignalFlags.NONE, self.receive)
            )
        except Exception:
            self.close()
            raise

    def bindings(self, entries):
        return {
            key: item.get("trigger_description") or "Desktop shortcut"
            for key, item in entries
            if key in self.actions
        }

    def receive(self, connection, sender_name, object_path, interface, signal, parameters):
        values = parameters.unpack()
        if not self.session or values[0] != self.session:
            return
        if signal == "Activated" and values[1] in self.keys:
            self.send(dict(event=self.actions[values[1]][2]))
        if signal == "ShortcutsChanged":
            self.keys = self.bindings(values[1])
            self.send(dict(event="portalShortcuts", shortcuts=self.keys))


class WaylandControls:
    def __init__(self, *, test):
        from gi.repository import Gio

        self.test = test
        self.notified = False
        name = "com.blitzrecorder.BlitzRecorder" + (".Test" if test else "")
        self.app = Gio.Application.new(name, Gio.ApplicationFlags.FLAGS_NONE)
        self.app.register(None)
        self.remote = self.app.get_is_remote()
        if self.remote:
            self.app.activate()

    def connect(self, *, show, stop):
        from gi.repository import Gio

        self.app.connect("activate", lambda app: show())
        for name, run in (("show", show), ("stop", stop)):
            action = Gio.SimpleAction.new(name, None)
            action.connect("activate", lambda action, variant, callback=run: callback())
            self.app.add_action(action)

    def indicate(self):
        from gi.repository import Gio

        if self.test or self.notified:
            return False
        note = Gio.Notification.new("BlitzRecorder is recording")
        note.set_body("Open BlitzRecorder to pause and see your recording controls.")
        note.set_default_action("app.show")
        note.add_button("Pause", "app.show")
        note.add_button("Stop and save", "app.stop")
        self.app.send_notification("recording", note)
        self.notified = True
        return False

    def clear(self):
        if self.notified:
            self.app.withdraw_notification("recording")
            self.notified = False
        return False


class ScreenCast(PortalSession):
    def __init__(self):
        from gi.repository import GLib

        super().__init__(CAST)
        try:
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
            self.window = properties.get("source_type") == 2
        except Exception:
            self.close()
            raise

    def snapshot(self, destination):
        source = self.stream(15)
        try:
            result = subprocess.run(
                [
                    "ffmpeg",
                    "-nostdin",
                    "-v",
                    "error",
                    "-f",
                    "yuv4mpegpipe",
                    "-i",
                    "pipe:0",
                    "-frames:v",
                    "1",
                    "-q:v",
                    "2",
                    "-update",
                    "1",
                    "-y",
                    destination,
                ],
                stdin=source.stdout,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
                timeout=7,
            )
            if result.returncode or not destination.is_file() or not destination.stat().st_size:
                raise RuntimeError("The chosen source did not return an image. Choose a screen or window again.")
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError("Screen preview timed out. Check the PipeWire screen sharing service.") from exc
        finally:
            source.stdout.close()
            if source.poll() is None:
                source.kill()
            source.wait()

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
