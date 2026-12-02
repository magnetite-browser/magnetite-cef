# window-resize-border

A frameless window inside another one has no resize border. CEF keeps the outer 4 points of every frameless window for resizing it, also of one with a parent, which the client places and sizes itself: those points never reached the page in the window, and under X11 a press there handed the window to the window manager, which resized it behind the client's back. Magnetite's pages and web panels are such windows, and a web panel's resize strip lies along its window's edge. Linux only.
