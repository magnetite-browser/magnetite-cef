# wayland-frameless

Under Wayland, a frameless window asks the compositor to leave its frame to the window (client-side decorations). CEF removed the frame on Windows and X11 only, so compositors such as COSMIC and KDE drew their title bar above Magnetite's own. Builds on `wayland-child-windows`, whose `UsesX11()` it uses. Linux only.
