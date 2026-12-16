# extension-popup-windows

An extension's popup whose anchor is out of sight floats in a window of its own. Magnetite keeps Chromium's toolbar out of sight above every page and opens popups from its own sidebar, so a popup used to sit anchored at the page's corner, closed on the first click into the page, and closed when another extension's popup opened. A change to Chromium (`patch/patches/magnetite_extension_popup_windows.patch`, added by this change) in `ExtensionPopup` and `ExtensionActionDelegateDesktop`:

- A popup floats when the button it is anchored to has no visible part (`ExtensionPopup::FloatsAt`). With Chromium's toolbar in sight, popups stay as they were.
- A floating popup shows the extension's name in a title row with a close button, and the title row moves it. It opens where the anchor puts it, a step down and to the right of each floating popup of the same page already there, and keeps its place on its page's window from then on, inside its display.
- It stays open while the page, the application or another window is used. It still closes on `window.close()`, Escape, unloading the extension, a security dialog, and with its page.
- While its page's window is hidden (another tab or space in front) it is hidden and frozen (`WebContents::SetPageFrozen`), and it comes back as it was with the page.
- Other extensions' popups stay open, and the action is not popped out into the toolbar. Opening the same extension's popup again on the same page (a click, `chrome.action.openPopup`) brings the open one to the front; while that one still loads, the second request is answered as not shown.

The same code on every platform; tried on macOS. Moving a popup by its title row is not expected to work under Linux, where Chromium does not drag bubbles. Chromium 160 changed a line next to the `DoTriggerPopup` change (`DCHECK_EQ` became `CHECK_EQ`), so the move to it refits that hunk.
