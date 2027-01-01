# A GTK 4 window titled by its argument, whose controls have no screen position.
import sys

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk

window = Gtk.Window(title=sys.argv[1])
box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
for name in ["Apples", "Pears"]:
    box.append(Gtk.CheckButton(label=name))
window.set_child(box)
window.present()
GLib.MainLoop().run()
