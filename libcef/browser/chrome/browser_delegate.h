// Copyright 2020 The Chromium Embedded Framework Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CEF_LIBCEF_BROWSER_CHROME_BROWSER_DELEGATE_H_
#define CEF_LIBCEF_BROWSER_CHROME_BROWSER_DELEGATE_H_
#pragma once

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/callback_forward.h"
#include "base/memory/ref_counted.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "chrome/browser/ui/page_action/page_action_icon_type.h"
#include "third_party/blink/public/mojom/page/draggable_region.mojom-forward.h"
#include "third_party/skia/include/core/SkRegion.h"
#include "ui/base/window_open_disposition.h"

class Browser;
class BrowserUiController;
class BrowserWebContentsDelegate;
class BrowserWindow;
class BrowserWindowInterface;
class DesktopBrowserWindowCapabilities;
class ExclusiveAccessManager;
class GURL;
class Profile;
class UnloadController;

namespace chrome {
class BrowserCommandController;
}

namespace content {
struct GlobalRenderFrameHostId;
class WebContents;
}  // namespace content

namespace extensions {
class WindowController;
}  // namespace extensions

namespace gfx {
class Rect;
}

namespace views {
class Widget;
}

namespace web_app {
class AppBrowserController;
}

namespace cef {

// Delegate for the chrome Browser object. Lifespan is controlled by the Browser
// object. See the ChromeBrowserDelegate documentation for additional details.
// Only accessed on the UI thread.
class BrowserDelegate {
 public:
  // Opaque ref-counted base class for CEF-specific parameters passed via
  // Browser::CreateParams::cef_params and possibly shared by multiple Browser
  // instances.
  class CreateParams : public base::RefCounted<CreateParams> {
   public:
    virtual ~CreateParams() = default;
  };

  // Called from the Browser constructor to create a new delegate.
  static std::unique_ptr<BrowserDelegate> Create(
      Browser* browser,
      scoped_refptr<CreateParams> cef_params,
      const BrowserWindowInterface* opener);

  // Called from BrowserWindowFeatures after the window and its controllers
  // have been initialized. The returned delegate is owned by that features
  // object and implements CEF's WebContents-specific behavior.
  static std::unique_ptr<BrowserWebContentsDelegate> CreateWebContentsDelegate(
      BrowserWindowInterface* browser,
      ExclusiveAccessManager& exclusive_access_manager,
      chrome::BrowserCommandController& command_controller,
      UnloadController& unload_controller,
      web_app::AppBrowserController* app_browser_controller,
      BrowserWindow& window,
      DesktopBrowserWindowCapabilities& capabilities,
      BrowserUiController& browser_ui_controller);

  // Optionally override Browser creation in
  // DevToolsWindow::CreateDevToolsBrowser. The returned Browser, if any, will
  // take ownership of |devtools_contents|.
  static Browser* CreateDevToolsBrowser(
      Profile* profile,
      BrowserWindowInterface* opener,
      content::WebContents* inspected_web_contents,
      std::unique_ptr<content::WebContents>& devtools_contents);

  // Magnetite: optionally override how the tab that an extension asks for
  // with chrome.tabs.create, or a tab of the normal window it asks for with
  // chrome.windows.create, is opened. |opener| is the Browser the extension
  // API chose for the tab. |index| is the place asked for among |opener|'s
  // tabs (-1: none) and |pinned| whether the tab is to be pinned. Returns
  // the new tab's WebContents, already owned by a new Browser and loading
  // |url|; nullptr if the tab was opened this way and the client closed it
  // meanwhile, so that no other tab is to be made; or no value to proceed
  // with default tab creation.
  static std::optional<content::WebContents*> OpenExtensionTab(
      BrowserWindowInterface* opener,
      const GURL& url,
      bool active,
      int index,
      bool pinned);

  // Magnetite: an extension pinned or unpinned the tab of |contents| with
  // chrome.tabs.update. An application that keeps pinned tabs of its own
  // hears of it as a process message to the browser's client that names the
  // browser process as its source, which no renderer's message does:
  // "magnetite.tab-pinned", with one bool argument.
  static void ExtensionPinnedTab(content::WebContents* contents, bool pinned);

  // Magnetite: an application can show each page as a browser of its own,
  // in a window of its own that is a child window of one of the
  // application's windows (CefWindowDelegate::GetParentWindow). To
  // extensions the browsers of one profile whose windows are child windows
  // of one parent window are the tabs of one window. A browser in a window
  // without a
  // parent, or a DevTools one, is a window of its own as in Chromium, and
  // for it these do what Chromium does. They are defined in
  // extension_window.cc.

  // The id extensions know the window of |browser| by: the same for every
  // browser of its profile in its parent window, for as long as one of them
  // is open.
  // std::nullopt for a window of its own, whose id is the browser's.
  static std::optional<int> ExtensionWindowId(BrowserWindowInterface* browser);

  // The same for the browser of the tab of |contents|, also while it closes.
  static std::optional<int> ExtensionWindowIdOfTab(
      content::WebContents* contents);

  // The browsers of that window with the profile of |browser|, in the order
  // of their tabs (see ExtensionTabIndex).
  static std::vector<BrowserWindowInterface*> ExtensionWindowBrowsers(
      BrowserWindowInterface* browser);

  // The browser of that window whose page is in front, the window's active
  // tab: of the browsers shown (of all of them while none is) the one
  // activated last.
  static BrowserWindowInterface* ExtensionWindowFront(
      BrowserWindowInterface* browser);

  // The window controller of the browser in front of the window of
  // |controller|'s browser. Extensions act on the window through it.
  static extensions::WindowController* ExtensionWindowFrontController(
      extensions::WindowController* controller);

  // Another browser may be in front of the window of |browser| than when
  // this was called last, as |browser| was activated, shown or hidden: its
  // tab is the window's active tab then, which extensions hear of
  // (chrome.tabs.onActivated, onHighlighted).
  static void ExtensionWindowFrontMayHaveChanged(
      BrowserWindowInterface* browser);

  // The window |widget| was shown or hidden (CefWindow::Show, Hide). Looks
  // at the front of the window of its browser, if it has one, once the
  // caller is done.
  static void ExtensionWindowShownOrHidden(views::Widget* widget);

  // Magnetite: an extension activates the tab of |contents| with
  // chrome.tabs.update. When that is a browser behind the one in front of
  // its window, its client hears of it after the extension's call, as a
  // process message that names the browser process as its source:
  // "magnetite.tab-activated", without arguments. The client brings the
  // page to the front.
  static void ExtensionActivatesTab(content::WebContents* contents);

  // Magnetite: an extension removes the tab of |contents| with
  // chrome.tabs.remove. An application that keeps its tabs itself hears of
  // it at once, as a process message to the browser's client that names the
  // browser process as its source: "magnetite.tab-removed", without
  // arguments. Returns true when the client handled it, which means it
  // closes the browser itself; Chromium closes the tab otherwise.
  static bool ExtensionRemovesTab(content::WebContents* contents);

  // Magnetite: an extension closes the window of |browser| with
  // chrome.windows.remove. When its tabs are browsers of their own, each one
  // with the profile of |browser| is closed as chrome.tabs.remove closes it
  // (ExtensionRemovesTab), and the parent window stays. Returns false for a
  // window of its own, which Chromium closes.
  static bool ExtensionClosesWindow(BrowserWindowInterface* browser);

  // Magnetite: the tabs of such a window are in the order the client gives
  // them, as the application lists its pages. Each browser has a place, and
  // a lower one comes first: what the client said last with
  // "magnetite.set-tab-order" (ExtensionSetsTabOrder), else the one
  // |kTabOrderKey| in the extra info it was made with names. A browser
  // without a place comes after those with one; browsers with the same
  // place are in the order they were made. A client gives each tab a place
  // of its own: a tab an extension makes at an index gets a place between
  // two others (ExtensionPlaceBeside). These are also defined in
  // extension_window.cc.

  // The key of the extra info a browser may be made with: its place among
  // the tabs of its window, an int or a double.
  static constexpr char kTabOrderKey[] = "magnetite_tab_order";

  // Extensions are told of the tab of |contents|, at its index now, as a
  // new tab (chrome.tabs.onCreated). Changes of its index are told from
  // there.
  static void ExtensionTabCreated(content::WebContents* contents);

  // The index of the tab of |browser| in its window to extensions: its
  // place among the tabs of the window. std::nullopt for a window of its
  // own, where the tab's index is its index in Chromium's tab strip.
  static std::optional<int> ExtensionTabIndex(BrowserWindowInterface* browser);

  // |browsers| with those that are the tabs of one window together, in the
  // order of their tabs, where the first of them was (chrome.tabs.query).
  static std::vector<BrowserWindowInterface*> ExtensionTabOrder(
      std::vector<BrowserWindowInterface*> browsers);

  // A new tab is to go to index |*index| of the window of |browser|
  // (chrome.tabs.create): returns the browser of the tab now there, which
  // the new tab goes before, and sets |*index| to 0; past the last tab,
  // the browser of the last one, which it goes after, and sets |*index| to
  // 1. Returns |browser| and leaves |*index| for a window of its own and
  // for no index (-1). OpenExtensionTab takes the two as they come back.
  static BrowserWindowInterface* ExtensionTabBeside(
      BrowserWindowInterface* browser,
      int* index);

  // The place for a new tab right before the tab of |browser| (right after
  // it for |after|), between that tab and the one next to it there.
  static double ExtensionPlaceBeside(BrowserWindowInterface* browser,
                                     bool after);

  // The client gives each browser named in |places| by its id
  // (CefBrowser::GetIdentifier) the place beside it: what it says with the
  // process message "magnetite.set-tab-order" to the browser process on a
  // frame of any of its browsers. Its arguments are the id of the last move
  // it has made (ExtensionMovesTabs; 0 for none), then a browser id and a
  // place for each of its tabs, in all of its windows: each message is the
  // whole order. Ids are ints, places ints or doubles. A browser of such a
  // window that the client named before and this message does not name has
  // no place from then on; one it has never named keeps the place it was
  // made with (|kTabOrderKey|). Extensions hear of the tabs whose order
  // changed since they were last told (chrome.tabs.onMoved) and of the tabs
  // that went to another window (onDetached, onAttached); the moves up to
  // |moved| are done.
  static void ExtensionSetsTabOrder(
      int moved,
      const std::vector<std::pair<int, double>>& places);

  // The tabs of a move, once it is done, those still open.
  using MovedTabs = base::OnceCallback<void(
      std::vector<base::WeakPtr<content::WebContents>>)>;

  // Magnetite: an extension moves the tabs of |tabs| (chrome.tabs.move): in
  // their window, or to the window |window_id|, the first to index |index|
  // among the tabs there that do not move (-1: after the last one; the
  // client places tabs beside those it gave a place, which come first) and
  // each further one right after the one before; without |window_id| only
  // those in the first tab's window move. Or, for |new_window|, to a new
  // window (chrome.windows.create with tabId). When the tabs are browsers of
  // their own, their client hears of each one as it is asked, during the
  // call, as a process message with the browser process as its source:
  // "magnetite.tab-moved", with four arguments: the id of the move (int),
  // the id of the browser (CefBrowser::GetIdentifier) whose tab it is to go
  // beside (int, 0 for none), whether after it (bool), and whether to a new
  // window (bool). The client places the page there, in the window of that
  // browser when it is another one, or in a new window, and then says
  // "magnetite.set-tab-order" (ExtensionSetsTabOrder) with the move's id.
  // Tabs that are in that order there already are left as they are. |done|
  // gets the tabs then, or after two seconds without an answer, or at once
  // when nothing is to move or the client was done during the call.
  // Returns false for tabs of windows of their own, and when the client
  // does not handle the first message, which go Chromium's way; true
  // otherwise, with |error| set when the call fails.
  static bool ExtensionMovesTabs(
      const std::vector<content::WebContents*>& tabs,
      std::optional<int> window_id,
      int index,
      bool new_window,
      std::string* error,
      MovedTabs done);

  virtual ~BrowserDelegate() = default;

  // Optionally override chrome::AddWebContents behavior. This is most often
  // called via Browser::AddNewContents for new popup browsers and provides an
  // opportunity for CEF to create a new Browser instead of proceeding with
  // default Browser or tab creation.
  virtual std::unique_ptr<content::WebContents> AddWebContents(
      std::unique_ptr<content::WebContents> new_contents) = 0;

  // Called immediately after |new_contents| is created via chrome::Navigate.
  // This is most often called for navigations targeting a new tab without a
  // pre-existing WebContents.
  virtual void OnWebContentsCreated(content::WebContents* new_contents) = 0;

  // Initialize the CEF browser host for a renderer-created popup. Called by
  // ChromeBrowserWebContentsDelegate after Chrome initializes the tab helpers.
  virtual void OnPopupWebContentsCreated(
      content::WebContents* source_contents,
      const content::GlobalRenderFrameHostId& opener_id,
      const std::string& frame_name,
      const GURL& target_url,
      content::WebContents* new_contents) = 0;

  // Add or remove ownership of the WebContents.
  virtual void SetAsDelegate(content::WebContents* web_contents,
                             bool set_delegate) = 0;

  // Return true to show the status bubble. This should consistently return the
  // same value for the lifespan of a Browser.
  virtual bool ShowStatusBubble(bool show_by_default) {
    return show_by_default;
  }

  // Return true to handle (or disable) a command. ID values come from
  // chrome/app/chrome_command_ids.h.
  virtual bool HandleCommand(int command_id,
                             WindowOpenDisposition disposition) {
    return false;
  }

  // Return true if the app menu item should be visible. ID values come from
  // chrome/app/chrome_command_ids.h.
  virtual bool IsAppMenuItemVisible(int command_id) { return true; }

  // Return true if the app menu item should be enabled. ID values come from
  // chrome/app/chrome_command_ids.h.
  virtual bool IsAppMenuItemEnabled(int command_id) { return true; }

  // Return true if the page action icon should be visible.
  virtual bool IsPageActionIconVisible(PageActionIconType icon_type) {
    return true;
  }

  enum class ToolbarButtonType {
    kCast_DEPRECATED = 0,
    kDownload_DEPRECATED,
    kSendTabToSelf_DEPRECATED,
    kSidePanel_DEPRECATED,
    kMedia,
    kTabSearch_DEPRECATED,
    kBatterySaver,
    kAvatar,
    kMaxValue = kAvatar,
  };

  // Return true if the toolbar button should be visible.
  virtual bool IsToolbarButtonVisible(ToolbarButtonType button_type) {
    return true;
  }

  // Optionally modify the bounding box for the Find bar.
  virtual void UpdateFindBarBoundingBox(gfx::Rect* bounds) {}

  // Optionally modify the top inset for dialogs.
  virtual void UpdateDialogTopInset(int* dialog_top_y) {}

  // Optionally override support for the specified window feature of type
  // Browser::WindowFeature (passed as underlying int to avoid circular
  // include).
  virtual std::optional<bool> SupportsWindowFeature(int feature) const {
    return std::nullopt;
  }

  // Returns true if draggable regions are supported.
  virtual bool SupportsDraggableRegion() const { return false; }

  // Update the window's draggable region, or forward the update to its
  // contents when window-level draggable regions are not supported.
  virtual void UpdateDraggableRegions(
      const std::vector<blink::mojom::DraggableRegionPtr>& regions,
      content::WebContents* contents) = 0;

  // Returns the draggable region, if any, relative to the web contents.
  // Called from PictureInPictureBrowserFrameView::NonClientHitTest and
  // BrowserView::ShouldDescendIntoChildForEventHandling.
  virtual const std::optional<SkRegion> GetDraggableRegion() const {
    return std::nullopt;
  }

  // Called at the end of a fullscreen transition.
  virtual void WindowFullscreenStateChanged() {}

  // Returns true if this browser is Views-hosted.
  virtual bool IsViewsHosted() const { return false; }

  // Returns true if this browser has a Views-hosted opener. Only
  // applicable for Browsers of type picture_in_picture and devtools.
  virtual bool HasViewsHostedOpener() const { return false; }
};

}  // namespace cef

#endif  // CEF_LIBCEF_BROWSER_CHROME_BROWSER_DELEGATE_H_
