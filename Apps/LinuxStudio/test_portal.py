import os
import subprocess
import threading
import time
import unittest

from gi.repository import Gio, GLib

from portal import BUS, PATH, SHORTCUTS, PortalShortcuts, WaylandControls

API = """
<node><interface name='org.freedesktop.portal.GlobalShortcuts'>
    <property name='version' type='u' access='read'/>
    <method name='CreateSession'>
        <arg direction='in' type='a{sv}'/><arg direction='out' type='o'/>
    </method>
    <method name='BindShortcuts'>
        <arg direction='in' type='o'/><arg direction='in' type='a(sa{sv})'/>
        <arg direction='in' type='s'/><arg direction='in' type='a{sv}'/><arg direction='out' type='o'/>
    </method>
</interface><interface name='org.freedesktop.portal.Session'>
    <method name='Close'/>
</interface></node>
"""


@unittest.skipUnless(os.environ.get("BR_PORTAL_TEST") == "1", "requires an isolated session bus")
class SessionTest(unittest.TestCase):
    def setUp(self):
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.closed = False
        self.loop = GLib.MainLoop()
        self.session = PATH + "/session/test/session1"
        self.failures = []
        self.ready = threading.Event()
        self.events = []
        self.refused = False
        self.context = GLib.MainContext.new()
        self.server = GLib.MainLoop.new(self.context, False)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop)
        self.assertTrue(self.ready.wait(3))

    def stop(self):
        self.server.quit()
        self.thread.join(timeout=3)
        self.assertFalse(self.thread.is_alive())
        self.assertEqual(self.failures, [])

    def serve(self):
        self.context.push_thread_default()
        ids = []
        owner = None
        try:
            api, session = Gio.DBusNodeInfo.new_for_xml(API).interfaces
            ids.append(self.bus.register_object(PATH, api, self.call, lambda *args: GLib.Variant("u", 2), None))
            ids.append(self.bus.register_object(self.session, session, self.call, None, None))
            owner = Gio.bus_own_name_on_connection(
                self.bus, BUS, Gio.BusNameOwnerFlags.DO_NOT_QUEUE, lambda *args: self.ready.set(), None
            )
            self.server.run()
        except BaseException as exc:
            self.failures.append(str(exc))
        finally:
            if owner:
                Gio.bus_unown_name(owner)
            for registration in ids:
                self.bus.unregister_object(registration)
            self.context.pop_thread_default()

    def call(self, bus, sender, path, interface, method, params, invocation):
        try:
            if method == "Close":
                self.assertEqual(path, self.session)
                self.closed = True
                invocation.return_value(None)
                return
            values = params.unpack()
            token = values[-1]["handle_token"]
            request = PATH + "/request/" + sender[1:].replace(".", "_") + "/" + token
            refusal = False
            if method == "CreateSession":
                self.assertTrue(values[0]["session_handle_token"].startswith("br"))
                result = {"session_handle": GLib.Variant("s", self.session)}
            else:
                self.assertEqual(values[0], self.session)
                self.assertEqual(method, "BindShortcuts")
                pairs = {key: info["preferred_trigger"] for key, info in values[1]}
                self.assertEqual(pairs, {"stop": "CTRL+SHIFT+r", "controls": "CTRL+ALT+h"})
                refusal = self.refused
                bound = [("stop", {"trigger_description": GLib.Variant("s", "Shift + F8")})]
                result = {"shortcuts": GLib.Variant("a(sa{sv})", bound)}
            invocation.return_value(GLib.Variant("(o)", (request,)))
            bus.emit_signal(
                sender,
                request,
                "org.freedesktop.portal.Request",
                "Response",
                GLib.Variant("(ua{sv})", (1 if refusal else 0, result)),
            )
        except BaseException as exc:
            self.failures.append(str(exc))
            invocation.return_dbus_error("org.freedesktop.portal.Error.Failed", str(exc))

    def activate(self, key, *, foreign=False):
        handle = "/another/session" if foreign else self.session
        self.bus.emit_signal(None, PATH, SHORTCUTS, "Activated", GLib.Variant("(osta{sv})", (handle, key, 42, {})))

    def drain(self):
        timer = GLib.timeout_add(125, self.loop.quit)
        self.loop.run()
        if self.loop.get_context().find_source_by_id(timer):
            GLib.source_remove(timer)

    def test_only_accepted_shortcuts_trigger_during_their_session(self):
        self.assertTrue(PortalShortcuts.available())
        binding = PortalShortcuts(send=self.events.append)
        self.assertEqual(binding.keys, {"stop": "Shift + F8"})
        self.activate("controls")
        self.activate("stop", foreign=True)
        self.activate("stop")
        self.drain()
        self.assertEqual(self.events, [{"event": "stopShortcut"}])
        self.bus.emit_signal(
            None,
            PATH,
            SHORTCUTS,
            "ShortcutsChanged",
            GLib.Variant(
                "(oa(sa{sv}))",
                (self.session, [("controls", {"trigger_description": GLib.Variant("s", "Alt + H")})]),
            ),
        )
        self.activate("stop")
        self.activate("controls")
        self.drain()
        self.assertEqual(
            self.events[1:],
            [
                {"event": "portalShortcuts", "shortcuts": {"controls": "Alt + H"}},
                {"event": "toggleControls"},
            ],
        )
        binding.close()
        self.assertTrue(self.closed)
        self.activate("controls")
        self.drain()
        self.assertEqual(len(self.events), 3)

    def test_declined_request_releases_session(self):
        self.refused = True
        with self.assertRaisesRegex(RuntimeError, "not enabled"):
            PortalShortcuts(send=self.events.append)
        self.assertTrue(self.closed)

    def test_relaunch_resurfaces_hidden_recording_and_notification_can_stop_it(self):
        controls = WaylandControls(test=True)
        self.assertFalse(controls.remote)
        controls.connect(show=lambda: self.events.append("show"), stop=lambda: self.events.append("stop"))
        child = subprocess.Popen(
            [
                "/usr/bin/python3",
                "-c",
                "from portal import WaylandControls; import time; assert WaylandControls(test=True).remote; time.sleep(0.1)",
            ]
        )
        try:
            deadline = time.monotonic() + 8
            while child.poll() is None and time.monotonic() < deadline:
                self.drain()
            self.assertEqual(child.poll(), 0)
            self.drain()
            self.assertEqual(self.events, ["show"])
            controls.app.activate_action("stop", None)
            self.assertEqual(self.events, ["show", "stop"])
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
