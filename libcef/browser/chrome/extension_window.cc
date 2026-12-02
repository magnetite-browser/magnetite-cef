// Copyright 2026 The Chromium Embedded Framework Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Magnetite: the browsers whose windows are child windows of one parent
// window are the tabs of one window to extensions. See browser_delegate.h.

#include <algorithm>
#include <optional>
#include <set>
#include <utility>
#include <vector>

#include "base/containers/flat_map.h"
#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/values.h"
#include "cef/libcef/browser/browser_host_base.h"
#include "cef/libcef/browser/chrome/browser_delegate.h"
#include "cef/libcef/browser/thread_util.h"
#include "cef/libcef/common/process_message_impl.h"
#include "chrome/browser/extensions/api/tabs/tabs_event_router.h"
#include "chrome/browser/extensions/api/tabs/tabs_windows_api.h"
#include "chrome/browser/extensions/browser_extension_window_controller.h"
#include "chrome/browser/extensions/extension_tab_util.h"
#include "chrome/browser/extensions/window_controller.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/tab_list/tab_list_interface.h"
#include "chrome/browser/tab_list/tab_list_interface_observer.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface_iterator.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/sessions/core/session_id.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/web_contents.h"
#include "ui/base/base_window.h"
#include "ui/views/widget/widget.h"

namespace cef {

namespace {

views::Widget* WidgetOf(BrowserWindowInterface* browser) {
  ui::BaseWindow* window = browser ? browser->GetWindow() : nullptr;
  return window ? views::Widget::GetWidgetForNativeWindow(
                      window->GetNativeWindow())
                : nullptr;
}

// The window that the window of |browser| is a child window of, which makes
// |browser| a tab of a window to extensions.
views::Widget* ParentOf(BrowserWindowInterface* browser) {
  if (!browser || browser->GetType() == BrowserWindowInterface::TYPE_DEVTOOLS) {
    return nullptr;
  }
  views::Widget* widget = WidgetOf(browser);
  return widget ? widget->parent() : nullptr;
}

// What extensions know of a window: its id, and the session id of the
// browser that was in front of it when that was last looked at (0 before).
struct Window {
  int id = 0;
  int front = 0;
};

// A window is the browsers of one profile in one parent window; the two
// pointers are only compared.
using WindowKey = std::pair<const void*, const void*>;

WindowKey KeyOf(views::Widget* parent, BrowserWindowInterface* browser) {
  return {parent, browser->GetProfile()};
}

base::flat_map<WindowKey, Window>& Windows() {
  static base::NoDestructor<base::flat_map<WindowKey, Window>> windows;
  return *windows;
}

// The window id each browser had, by the browser's session id: a closing
// browser has left its parent window before its tab and window are gone,
// which extensions still hear of as the window's.
base::flat_map<int, int>& LastWindowIds() {
  static base::NoDestructor<base::flat_map<int, int>> last_window_ids;
  return *last_window_ids;
}

bool IsShown(BrowserWindowInterface* browser) {
  views::Widget* widget = WidgetOf(browser);
  return widget && !widget->IsClosed() && widget->IsVisible();
}

// Sends the process message |name|, without arguments, to the client of the
// browser of |contents| with the browser process as its source. Returns the
// client's answer: whether it handled the message.
bool TellClient(content::WebContents* contents, const char* name) {
  auto browser = CefBrowserHostBase::GetBrowserForContents(contents);
  if (!browser) {
    return false;
  }
  auto client = browser->GetClient();
  auto frame = browser->GetMainFrame();
  if (!client || !frame) {
    return false;
  }
  CefRefPtr<CefProcessMessageImpl> message(
      new CefProcessMessageImpl(name, base::ListValue(), /*read_only=*/true));
  return client->OnProcessMessageReceived(browser.get(), frame, PID_BROWSER,
                                          message.get());
}

}  // namespace

// static
std::optional<int> BrowserDelegate::ExtensionWindowId(
    BrowserWindowInterface* browser) {
  if (!browser) {
    return std::nullopt;
  }
  base::flat_map<int, int>& last_window_ids = LastWindowIds();
  const int browser_id = browser->GetSessionID().id();
  views::Widget* parent = ParentOf(browser);
  if (!parent) {
    auto last = last_window_ids.find(browser_id);
    if (last == last_window_ids.end()) {
      return std::nullopt;
    }
    views::Widget* widget = WidgetOf(browser);
    if (widget && !widget->IsClosed()) {
      // Open in a window of its own now.
      last_window_ids.erase(last);
      return std::nullopt;
    }
    return last->second;
  }
  if (!last_window_ids.contains(browser_id)) {
    // A new browser: forget the browsers and the windows that are gone. A
    // window is gone with its last browser, also when a later parent window
    // has its address.
    std::vector<int> open;
    std::vector<WindowKey> open_windows;
    for (BrowserWindowInterface* candidate : GetAllBrowserWindowInterfaces()) {
      if (candidate == browser) {
        continue;
      }
      open.push_back(candidate->GetSessionID().id());
      if (views::Widget* candidate_parent = ParentOf(candidate)) {
        open_windows.push_back(KeyOf(candidate_parent, candidate));
      }
    }
    base::EraseIf(last_window_ids, [&](const auto& entry) {
      return !std::ranges::contains(open, entry.first);
    });
    base::EraseIf(Windows(), [&](const auto& entry) {
      return !std::ranges::contains(open_windows, entry.first);
    });
  }
  Window& window = Windows()[KeyOf(parent, browser)];
  if (window.id <= 0) {
    // A session id that no browser has, so that it stays when the browser
    // whose page came first closes.
    window.id = SessionID::NewUnique().id();
  }
  last_window_ids.insert_or_assign(browser_id, window.id);
  return window.id;
}

// static
std::optional<int> BrowserDelegate::ExtensionWindowIdOfTab(
    content::WebContents* contents) {
  tabs::TabInterface* tab = tabs::TabInterface::MaybeGetFromContents(contents);
  if (BrowserWindowInterface* browser =
          tab ? tab->GetBrowserWindowInterface() : nullptr) {
    return ExtensionWindowId(browser);
  }
  // Out of its browser while it closes.
  const auto last = LastWindowIds().find(
      sessions::SessionTabHelper::IdForWindowContainingTab(contents).id());
  if (last == LastWindowIds().end()) {
    return std::nullopt;
  }
  return last->second;
}

// static
std::vector<BrowserWindowInterface*> BrowserDelegate::ExtensionWindowBrowsers(
    BrowserWindowInterface* browser) {
  views::Widget* parent = ParentOf(browser);
  if (!parent) {
    return {browser};
  }
  std::vector<BrowserWindowInterface*> browsers;
  for (BrowserWindowInterface* candidate : GetAllBrowserWindowInterfaces()) {
    if (candidate->GetProfile() == browser->GetProfile() &&
        ParentOf(candidate) == parent) {
      browsers.push_back(candidate);
    }
  }
  if (!std::ranges::contains(browsers, browser)) {
    browsers.push_back(browser);
  }
  // Session ids are handed out in order.
  std::ranges::sort(browsers, {}, [](BrowserWindowInterface* candidate) {
    return candidate->GetSessionID().id();
  });
  return browsers;
}

// static
BrowserWindowInterface* BrowserDelegate::ExtensionWindowFront(
    BrowserWindowInterface* browser) {
  views::Widget* parent = ParentOf(browser);
  if (!parent) {
    return browser;
  }
  BrowserWindowInterface* activated_last = nullptr;
  BrowserWindowInterface* shown = nullptr;
  ForEachCurrentBrowserWindowInterfaceOrderedByActivation(
      [&](BrowserWindowInterface* candidate) {
        if (candidate->GetProfile() != browser->GetProfile() ||
            ParentOf(candidate) != parent) {
          return true;
        }
        if (!activated_last) {
          activated_last = candidate;
        }
        if (IsShown(candidate)) {
          shown = candidate;
          return false;
        }
        return true;
      });
  if (shown) {
    return shown;
  }
  // One shown that was never activated.
  for (BrowserWindowInterface* candidate : GetAllBrowserWindowInterfaces()) {
    if (candidate->GetProfile() == browser->GetProfile() &&
        ParentOf(candidate) == parent && IsShown(candidate)) {
      return candidate;
    }
  }
  return activated_last ? activated_last : browser;
}

// static
extensions::WindowController* BrowserDelegate::ExtensionWindowFrontController(
    extensions::WindowController* controller) {
  BrowserWindowInterface* browser =
      controller ? controller->GetBrowserWindowInterface() : nullptr;
  if (!browser) {
    return controller;
  }
  BrowserWindowInterface* front = ExtensionWindowFront(browser);
  if (front == browser) {
    return controller;
  }
  extensions::WindowController* front_controller =
      extensions::BrowserExtensionWindowController::From(front);
  return front_controller ? front_controller : controller;
}

// static
void BrowserDelegate::ExtensionWindowFrontMayHaveChanged(
    BrowserWindowInterface* browser) {
  views::Widget* parent = ParentOf(browser);
  if (!parent || !ExtensionWindowId(browser)) {
    return;
  }
  BrowserWindowInterface* front = ExtensionWindowFront(browser);
  Window& window = Windows()[KeyOf(parent, browser)];
  const int before = std::exchange(window.front, front->GetSessionID().id());
  if (before == 0 || before == window.front) {
    // The window's first browser came to the front as its tab was added,
    // which Chromium told extensions of.
    return;
  }
  // A private profile's events come from the router of its original one.
  extensions::TabsWindowsAPI* api = extensions::TabsWindowsAPI::Get(
      front->GetProfile()->GetOriginalProfile());
  TabListInterface* tab_list = TabListInterface::From(front);
  tabs::TabInterface* tab = tab_list ? tab_list->GetActiveTab() : nullptr;
  TabListInterfaceObserver* router = api ? api->tabs_event_router() : nullptr;
  if (!router || !tab ||
      !extensions::ExtensionTabUtil::BrowserSupportsTabs(front)) {
    return;
  }
  router->OnActiveTabChanged(*tab_list, tab);
  router->OnHighlightedTabsChanged(*tab_list, {tab});
}

// static
void BrowserDelegate::ExtensionWindowShownOrHidden(views::Widget* widget) {
  if (!widget) {
    return;
  }
  // Looked at afterwards: an application shows one page and hides another
  // in one go, and only then is one of them in front.
  CEF_POST_TASK(CEF_UIT,
                base::BindOnce(
                    [](base::WeakPtr<views::Widget> widget) {
                      if (!widget) {
                        return;
                      }
                      for (BrowserWindowInterface* browser :
                           GetAllBrowserWindowInterfaces()) {
                        if (WidgetOf(browser) == widget.get()) {
                          ExtensionWindowFrontMayHaveChanged(browser);
                        }
                      }
                    },
                    widget->GetWeakPtr()));
}

// static
void BrowserDelegate::ExtensionActivatesTab(content::WebContents* contents) {
  tabs::TabInterface* tab = tabs::TabInterface::MaybeGetFromContents(contents);
  BrowserWindowInterface* browser =
      tab ? tab->GetBrowserWindowInterface() : nullptr;
  if (!ParentOf(browser) || ExtensionWindowFront(browser) == browser) {
    return;
  }
  // Told after the extension's call returns, so that the client is not
  // called back from inside it.
  CEF_POST_TASK(CEF_UIT,
                base::BindOnce(
                    [](base::WeakPtr<content::WebContents> contents) {
                      if (contents) {
                        TellClient(contents.get(), "magnetite.tab-activated");
                      }
                    },
                    contents->GetWeakPtr()));
}

// static
bool BrowserDelegate::ExtensionRemovesTab(content::WebContents* contents) {
  // Asked during the extension's call: the answer decides who closes the
  // tab. A client closes it after returning, never from inside.
  return TellClient(contents, "magnetite.tab-removed");
}

// static
bool BrowserDelegate::ExtensionClosesWindow(BrowserWindowInterface* browser) {
  if (!ParentOf(browser)) {
    return false;
  }
  for (BrowserWindowInterface* tab_browser : ExtensionWindowBrowsers(browser)) {
    TabListInterface* tab_list = TabListInterface::From(tab_browser);
    tabs::TabInterface* tab = tab_list ? tab_list->GetActiveTab() : nullptr;
    if (tab && ExtensionRemovesTab(tab->GetContents())) {
      continue;
    }
    if (ui::BaseWindow* window = tab_browser->GetWindow()) {
      window->Close();
    }
  }
  return true;
}

}  // namespace cef
