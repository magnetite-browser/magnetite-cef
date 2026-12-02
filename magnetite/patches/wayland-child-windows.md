# wayland-child-windows

Under Wayland, a window with a parent is a subsurface of that parent, which keeps its place in it; Magnetite's pages are such windows. CEF made it a toplevel and set it up with X11 calls, the last of which stops the program under Wayland. With the patch those calls run under X11 only. Linux only.
