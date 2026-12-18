// Copyright 2026 The Chromium Embedded Framework Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Magnetite: the browsers whose windows are child windows of one parent
// window are the tabs of one window to extensions. See browser_delegate.h.

#include <algorithm>
#include <cmath>
#include <limits>
#include <map>
#include <optional>
#include <set>
#include <utility>
#include <vector>

#include "base/containers/flat_map.h"
#include "base/functional/bind.h"
#include "base/memory/scoped_refptr.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/strings/string_number_conversions.h"
#include "base/time/time.h"
#include "base/values.h"
#include "cef/libcef/browser/browser_host_base.h"
#include "cef/libcef/browser/chrome/browser_delegate.h"
#include "cef/libcef/browser/thread_util.h"
#include "cef/libcef/common/process_message_impl.h"
#include "chrome/browser/extensions/api/tabs/tabs_constants.h"
#include "chrome/browser/extensions/api/tabs/tabs_event_router.h"
#include "chrome/browser/extensions/api/tabs/tabs_windows_api.h"
#include "chrome/browser/extensions/browser_extension_window_controller.h"
#include "chrome/browser/extensions/extension_tab_util.h"
#include "chrome/browser/extensions/window_controller.h"
#include "chrome/browser/extensions/window_controller_list.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/tab_list/tab_list_interface.h"
#include "chrome/browser/tab_list/tab_list_interface_observer.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface_iterator.h"
#include "components/sessions/content/session_tab_helper.h"
#include "components/sessions/core/session_id.h"
#include "chrome/common/extensions/api/tabs.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/event_router.h"
#include "extensions/browser/extension_event_histogram_value.h"
#include "extensions/common/error_utils.h"
#include "extensions/common/event_args.h"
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

// Sends the process message |name| with |arguments| to the client of the
// browser of |contents| with the browser process as its source. Returns the
// client's answer: whether it handled the message.
bool TellClient(content::WebContents* contents,
                const char* name,
                base::ListValue arguments = {}) {
  auto browser =
      contents ? CefBrowserHostBase::GetBrowserForContents(contents) : nullptr;
  if (!browser) {
    return false;
  }
  auto client = browser->GetClient();
  auto frame = browser->GetMainFrame();
  if (!client || !frame) {
    return false;
  }
  CefRefPtr<CefProcessMessageImpl> message(
      new CefProcessMessageImpl(name, std::move(arguments), /*read_only=*/true));
  return client->OnProcessMessageReceived(browser.get(), frame, PID_BROWSER,
                                          message.get());
}

// The tab of |browser|, a browser of its own with one tab.
content::WebContents* ContentsOf(BrowserWindowInterface* browser) {
  TabListInterface* tab_list =
      browser ? TabListInterface::From(browser) : nullptr;
  tabs::TabInterface* tab = tab_list ? tab_list->GetActiveTab() : nullptr;
  return tab ? tab->GetContents() : nullptr;
}

BrowserWindowInterface* BrowserOf(content::WebContents* contents) {
  tabs::TabInterface* tab =
      contents ? tabs::TabInterface::MaybeGetFromContents(contents) : nullptr;
  return tab ? tab->GetBrowserWindowInterface() : nullptr;
}

// The place the client gave each browser among the tabs of its window, by
// the browser's session id (BrowserDelegate::ExtensionSetsTabOrder).
// Infinity: none any more.
base::flat_map<int, double>& Places() {
  static base::NoDestructor<base::flat_map<int, double>> places;
  return *places;
}

double PlaceOf(BrowserWindowInterface* browser) {
  constexpr double kNone = std::numeric_limits<double>::infinity();
  const int id = browser->GetSessionID().id();
  if (auto place = Places().find(id); place != Places().end()) {
    return place->second;
  }
  // The one it was made with, until the client names it. None once its tab
  // is gone.
  double place = kNone;
  content::WebContents* contents = ContentsOf(browser);
  auto cef_browser =
      contents ? CefBrowserHostBase::GetBrowserForContents(contents) : nullptr;
  CefRefPtr<CefDictionaryValue> extra_info =
      cef_browser && cef_browser->browser_info()
          ? cef_browser->browser_info()->extra_info()
          : nullptr;
  const CefString key(BrowserDelegate::kTabOrderKey);
  if (extra_info && extra_info->HasKey(key)) {
    switch (extra_info->GetType(key)) {
      case VTYPE_INT:
        place = extra_info->GetInt(key);
        break;
      case VTYPE_DOUBLE:
        place = extra_info->GetDouble(key);
        break;
      default:
        break;
    }
  }
  return place;
}

// What extensions were last told of the tabs of each window: the session
// ids of its browsers in the order of their tabs, by window id.
std::map<int, std::vector<int>>& ToldTabs() {
  static base::NoDestructor<std::map<int, std::vector<int>>> told;
  return *told;
}

// A browser extensions were told of as a new tab (chrome.tabs.onCreated)
// that ToldTabs does not have yet: its session id, the window and the index
// it was told, and the session id of the tab right before it then (none:
// it was the first).
struct CreatedTab {
  int id = 0;
  int window_id = 0;
  int index = 0;
  std::optional<int> after;
};

// Those browsers, in the order extensions were told of them.
std::vector<CreatedTab>& CreatedTabs() {
  static base::NoDestructor<std::vector<CreatedTab>> created;
  return *created;
}

// Tells extensions of a change of the tab of |browser| (chrome.tabs.onMoved,
// onDetached, onAttached), with |info| as the event's second argument.
void TellTabEvent(BrowserWindowInterface* browser,
                  extensions::events::HistogramValue histogram_value,
                  const char* event_name,
                  base::DictValue info) {
  content::WebContents* contents = ContentsOf(browser);
  Profile* profile = browser->GetProfile();
  extensions::EventRouter* router =
      profile ? extensions::EventRouter::Get(profile) : nullptr;
  if (!contents || !router) {
    return;
  }
  auto arguments = base::MakeRefCounted<extensions::EventArgs>();
  arguments->data.Append(extensions::ExtensionTabUtil::GetTabId(contents));
  arguments->data.Append(std::move(info));
  router->BroadcastEvent(std::make_unique<extensions::Event>(
      histogram_value, event_name, std::move(arguments), profile));
}

// The longest run of |positions| that rises, as indexes into it: the tabs
// that keep their order, which need no event.
std::vector<size_t> LongestRise(const std::vector<size_t>& positions) {
  // tails[k]: the index of the smallest last position of a rise of k + 1.
  std::vector<size_t> tails;
  std::vector<size_t> before(positions.size(), positions.size());
  for (size_t i = 0; i < positions.size(); ++i) {
    auto at = std::ranges::lower_bound(tails, positions[i], {},
                                       [&](size_t k) { return positions[k]; });
    if (at != tails.begin()) {
      before[i] = *(at - 1);
    }
    if (at == tails.end()) {
      tails.push_back(i);
    } else {
      *at = i;
    }
  }
  std::vector<size_t> rise;
  for (size_t i = tails.empty() ? positions.size() : tails.back();
       i < positions.size(); i = before[i]) {
    rise.push_back(i);
  }
  std::ranges::reverse(rise);
  return rise;
}

// Tells extensions what changed in the order of the tabs of the windows
// whose tabs are browsers of their own since they were last told: a tab
// that went to another window (chrome.tabs.onDetached, then onAttached),
// and the tabs that moved within their window (onMoved), each event with
// the indexes of the tabs as they are after the events before it. Tabs that
// closed, and new ones, extensions heard of from Chromium (onRemoved,
// onCreated): a new one is where it was told to be from then on.
void TellTabChanges() {
  // Each such window's browsers now, in the order of their tabs.
  std::map<int, std::vector<BrowserWindowInterface*>> now;
  base::flat_map<int, int> window_of;
  base::flat_map<int, BrowserWindowInterface*> browser_of;
  for (BrowserWindowInterface* browser : GetAllBrowserWindowInterfaces()) {
    if (!ParentOf(browser)) {
      continue;
    }
    const std::optional<int> window_id =
        BrowserDelegate::ExtensionWindowId(browser);
    if (!window_id || now.contains(*window_id)) {
      continue;
    }
    now[*window_id] = BrowserDelegate::ExtensionWindowBrowsers(browser);
    for (BrowserWindowInterface* tab : now[*window_id]) {
      window_of[tab->GetSessionID().id()] = *window_id;
      browser_of[tab->GetSessionID().id()] = tab;
    }
  }
  std::map<int, std::vector<int>>& told = ToldTabs();

  // New tabs where they were told to be, in the order they were told: right
  // after the tab before them then, which tabs closed or made meanwhile do
  // not shift; at their index when that tab is not known here.
  std::vector<CreatedTab> created;
  std::swap(created, CreatedTabs());
  // A tab closed since goes in too, as the place of those after it: the
  // pass below takes it out without an event.
  for (const CreatedTab& tab : created) {
    if (std::ranges::any_of(told, [&](const auto& window) {
          return std::ranges::contains(window.second, tab.id);
        })) {
      continue;
    }
    std::vector<int>& tabs = told[tab.window_id];
    size_t at = 0;
    if (tab.after) {
      const auto after = std::ranges::find(tabs, *tab.after);
      at = after != tabs.end()
               ? static_cast<size_t>(after - tabs.begin()) + 1
               : std::min<size_t>(std::max(tab.index, 0), tabs.size());
    }
    tabs.insert(tabs.begin() + at, tab.id);
  }

  // Gone from a window: closed, or detached for another one.
  std::set<int> detached;
  for (auto& [window_id, tabs] : told) {
    for (size_t i = 0; i < tabs.size();) {
      const int id = tabs[i];
      auto window = window_of.find(id);
      if (window != window_of.end() && window->second == window_id) {
        ++i;
        continue;
      }
      if (window != window_of.end()) {
        base::DictValue info;
        info.Set("oldWindowId", window_id);
        info.Set("oldPosition", static_cast<int>(i));
        TellTabEvent(browser_of[id], extensions::events::TABS_ON_DETACHED,
                     extensions::api::tabs::OnDetached::kEventName,
                     std::move(info));
        detached.insert(id);
      }
      tabs.erase(tabs.begin() + i);
    }
  }
  std::erase_if(told,
                [&](const auto& window) { return !now.contains(window.first); });

  for (const auto& [window_id, browsers] : now) {
    std::vector<int>& tabs = told[window_id];
    // The tabs extensions know in this window, in their order now.
    std::vector<int> order;
    for (BrowserWindowInterface* browser : browsers) {
      if (std::ranges::contains(tabs, browser->GetSessionID().id())) {
        order.push_back(browser->GetSessionID().id());
      }
    }
    // Those that keep their order stay; each other one moves right after
    // the tab before it in the order now, taken in that order.
    std::vector<size_t> positions;
    for (int id : order) {
      positions.push_back(
          static_cast<size_t>(std::ranges::find(tabs, id) - tabs.begin()));
    }
    std::set<int> stay;
    for (size_t k : LongestRise(positions)) {
      stay.insert(order[k]);
    }
    for (size_t k = 0; k < order.size(); ++k) {
      if (stay.contains(order[k])) {
        continue;
      }
      const int from =
          static_cast<int>(std::ranges::find(tabs, order[k]) - tabs.begin());
      tabs.erase(tabs.begin() + from);
      const int to =
          k == 0 ? 0
                 : static_cast<int>(std::ranges::find(tabs, order[k - 1]) -
                                    tabs.begin()) +
                       1;
      tabs.insert(tabs.begin() + to, order[k]);
      if (from == to) {
        continue;
      }
      base::DictValue info;
      info.Set(extensions::tabs_constants::kWindowIdKey, window_id);
      info.Set("fromIndex", from);
      info.Set("toIndex", to);
      TellTabEvent(browser_of[order[k]], extensions::events::TABS_ON_MOVED,
                   extensions::api::tabs::OnMoved::kEventName,
                   std::move(info));
    }
    // Then those new to this window, each at its index.
    for (size_t k = 0; k < browsers.size(); ++k) {
      const int id = browsers[k]->GetSessionID().id();
      if (k < tabs.size() && tabs[k] == id) {
        continue;
      }
      tabs.insert(tabs.begin() + std::min(k, tabs.size()), id);
      if (!detached.contains(id)) {
        continue;
      }
      base::DictValue info;
      info.Set("newWindowId", window_id);
      info.Set("newPosition", static_cast<int>(k));
      TellTabEvent(browsers[k], extensions::events::TABS_ON_ATTACHED,
                   extensions::api::tabs::OnAttached::kEventName,
                   std::move(info));
    }
  }
}

// A move an extension asked for (BrowserDelegate::ExtensionMovesTabs) that
// waits for the client: done once the client says the move with id
// |request| is.
struct PendingMove {
  int request = 0;
  std::vector<base::WeakPtr<content::WebContents>> tabs;
  BrowserDelegate::MovedTabs done;
};

std::vector<PendingMove>& PendingMoves() {
  static base::NoDestructor<std::vector<PendingMove>> moves;
  return *moves;
}

// The id of the last move that is done: the client may say so while it is
// still being asked about it.
int& LastFinishedMove() {
  static int last = 0;
  return last;
}

// The moves up to |request| are done: the calls that waited for them end.
// Extensions are to have heard what changed (TellTabChanges).
void FinishMoves(int request) {
  LastFinishedMove() = std::max(LastFinishedMove(), request);
  std::vector<PendingMove> finished;
  std::erase_if(PendingMoves(), [&](PendingMove& move) {
    if (move.request > request) {
      return false;
    }
    finished.push_back(std::move(move));
    return true;
  });
  for (PendingMove& move : finished) {
    std::move(move.done).Run(std::move(move.tabs));
  }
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
    base::EraseIf(Places(), [&](const auto& entry) {
      return entry.first != browser_id &&
             !std::ranges::contains(open, entry.first);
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
  // By place, then by when they were made: session ids are handed out in
  // order.
  std::ranges::sort(browsers, {}, [](BrowserWindowInterface* candidate) {
    return std::make_pair(PlaceOf(candidate), candidate->GetSessionID().id());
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
                      // A browser shown in another parent window went
                      // there.
                      TellTabChanges();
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

// static
void BrowserDelegate::ExtensionTabCreated(content::WebContents* contents) {
  BrowserWindowInterface* browser = BrowserOf(contents);
  const std::optional<int> window_id =
      ParentOf(browser) ? ExtensionWindowId(browser) : std::nullopt;
  if (!window_id) {
    return;
  }
  // Told once, the first time.
  const int id = browser->GetSessionID().id();
  if (std::ranges::any_of(CreatedTabs(), [id](const CreatedTab& tab) {
        return tab.id == id;
      })) {
    return;
  }
  const std::vector<BrowserWindowInterface*> tabs =
      ExtensionWindowBrowsers(browser);
  const auto at = std::ranges::find(tabs, browser);
  CreatedTab created{.id = id,
                     .window_id = *window_id,
                     .index = static_cast<int>(at - tabs.begin())};
  if (at != tabs.begin() && at != tabs.end()) {
    created.after = (*(at - 1))->GetSessionID().id();
  }
  CreatedTabs().push_back(created);
}

// static
std::optional<int> BrowserDelegate::ExtensionTabIndex(
    BrowserWindowInterface* browser) {
  if (!ParentOf(browser)) {
    return std::nullopt;
  }
  const std::vector<BrowserWindowInterface*> tabs =
      ExtensionWindowBrowsers(browser);
  return static_cast<int>(std::ranges::find(tabs, browser) - tabs.begin());
}

// static
std::vector<BrowserWindowInterface*> BrowserDelegate::ExtensionTabOrder(
    std::vector<BrowserWindowInterface*> browsers) {
  std::vector<BrowserWindowInterface*> ordered;
  for (BrowserWindowInterface* browser : browsers) {
    if (std::ranges::contains(ordered, browser)) {
      continue;
    }
    if (!ParentOf(browser)) {
      ordered.push_back(browser);
      continue;
    }
    for (BrowserWindowInterface* tab : ExtensionWindowBrowsers(browser)) {
      if (std::ranges::contains(browsers, tab)) {
        ordered.push_back(tab);
      }
    }
  }
  return ordered;
}

// static
BrowserWindowInterface* BrowserDelegate::ExtensionTabBeside(
    BrowserWindowInterface* browser,
    int* index) {
  if (*index < 0 || !ParentOf(browser)) {
    return browser;
  }
  const std::vector<BrowserWindowInterface*> tabs =
      ExtensionWindowBrowsers(browser);
  if (static_cast<size_t>(*index) < tabs.size()) {
    BrowserWindowInterface* at = tabs[*index];
    *index = 0;
    return at;
  }
  *index = 1;
  return tabs.back();
}

// static
double BrowserDelegate::ExtensionPlaceBeside(BrowserWindowInterface* browser,
                                             bool after) {
  const double here = PlaceOf(browser);
  const std::vector<BrowserWindowInterface*> tabs =
      ExtensionWindowBrowsers(browser);
  const auto at = std::ranges::find(tabs, browser);
  std::optional<double> next;
  if (after && at != tabs.end() && at + 1 != tabs.end()) {
    next = PlaceOf(*(at + 1));
  } else if (!after && at != tabs.begin() && at != tabs.end()) {
    next = PlaceOf(*(at - 1));
  }
  if (!std::isfinite(here)) {
    return here;
  }
  if (!next || !std::isfinite(*next)) {
    return after ? here + 1 : here - 1;
  }
  return (here + *next) / 2;
}

// static
void BrowserDelegate::ExtensionSetsTabOrder(
    int moved,
    const std::vector<std::pair<int, double>>& places) {
  std::vector<int> placed;
  for (const auto& [browser_id, place] : places) {
    auto host = CefBrowserHostBase::GetBrowserForBrowserId(browser_id);
    BrowserWindowInterface* browser =
        host ? BrowserOf(host->GetWebContents()) : nullptr;
    if (!browser) {
      continue;
    }
    Places()[browser->GetSessionID().id()] = place;
    placed.push_back(browser->GetSessionID().id());
  }
  // The others of such windows that the client named before have no place
  // any more. One it has never named keeps the place it was made with
  // (PlaceOf): a new one the client has not got to yet stays there.
  for (BrowserWindowInterface* browser : GetAllBrowserWindowInterfaces()) {
    auto place = Places().find(browser->GetSessionID().id());
    if (ParentOf(browser) && place != Places().end() &&
        !std::ranges::contains(placed, browser->GetSessionID().id())) {
      place->second = std::numeric_limits<double>::infinity();
    }
  }
  TellTabChanges();
  FinishMoves(moved);
}

// static
bool BrowserDelegate::ExtensionMovesTabs(
    const std::vector<content::WebContents*>& tabs,
    std::optional<int> window_id,
    int index,
    bool new_window,
    std::string* error,
    MovedTabs done) {
  std::vector<BrowserWindowInterface*> browsers;
  for (content::WebContents* contents : tabs) {
    browsers.push_back(BrowserOf(contents));
  }
  const auto own = [](BrowserWindowInterface* browser) {
    return ParentOf(browser) != nullptr;
  };
  if (browsers.empty() || std::ranges::none_of(browsers, own)) {
    return false;
  }
  if (!std::ranges::all_of(browsers, own)) {
    *error = extensions::ExtensionTabUtil::kCanOnlyMoveTabsWithinNormalWindowsError;
    return true;
  }

  // The tabs of the window they go to, as they are now.
  std::vector<BrowserWindowInterface*> target;
  if (!new_window) {
    BrowserWindowInterface* first = browsers.front();
    if (!window_id || window_id == ExtensionWindowId(first)) {
      target = ExtensionWindowBrowsers(first);
    } else {
      for (BrowserWindowInterface* candidate : GetAllBrowserWindowInterfaces()) {
        if (ParentOf(candidate) && ExtensionWindowId(candidate) == window_id &&
            candidate->GetProfile() == first->GetProfile()) {
          target = ExtensionWindowBrowsers(candidate);
          break;
        }
      }
    }
    if (target.empty()) {
      // A window of another profile, a window of its own (a pop-up), or
      // none.
      bool exists = false;
      for (extensions::WindowController* controller :
           *extensions::WindowControllerList::GetInstance()) {
        exists |= controller->GetWindowId() == *window_id;
      }
      *error =
          exists
              ? extensions::ExtensionTabUtil::kCanOnlyMoveTabsWithinNormalWindowsError
              : extensions::ErrorUtils::FormatErrorMessage(
                    extensions::ExtensionTabUtil::kWindowNotFoundError,
                    base::NumberToString(*window_id));
      return true;
    }
    for (BrowserWindowInterface* browser : browsers) {
      if (browser->GetProfile() != target.front()->GetProfile()) {
        *error = extensions::ExtensionTabUtil::
            kCanOnlyMoveTabsWithinSameProfileError;
        return true;
      }
    }
  }

  std::vector<base::WeakPtr<content::WebContents>> moved;
  for (content::WebContents* contents : tabs) {
    moved.push_back(contents->GetWeakPtr());
  }

  // Without a window, a tab of another window than the first tab's stays
  // where it is: it is not to change windows.
  std::vector<BrowserWindowInterface*> moving = browsers;
  if (!new_window && !window_id) {
    std::erase_if(moving, [&](BrowserWindowInterface* tab) {
      return !std::ranges::contains(target, tab);
    });
  }

  // The first tab goes to |index| among the tabs of the window that do not
  // move, beside |first_beside|. The client places tabs only beside those it
  // gave a place, which come first: past them is after the last of them.
  // When the tabs that move are all of the window's, the first stays where
  // it is, or, from another window, goes before the first of them there.
  BrowserWindowInterface* first_beside = nullptr;
  bool first_after = false;
  if (!new_window) {
    std::vector<BrowserWindowInterface*> others = target;
    std::erase_if(others, [&](BrowserWindowInterface* tab) {
      return std::ranges::contains(moving, tab);
    });
    const size_t placed = static_cast<size_t>(
        std::ranges::count_if(others, [](BrowserWindowInterface* tab) {
          return std::isfinite(PlaceOf(tab));
        }));
    size_t at =
        index < 0 ? others.size() : std::min<size_t>(index, others.size());
    if (placed > 0) {
      at = std::min(at, placed);
    }
    std::vector<BrowserWindowInterface*> wanted = others;
    wanted.insert(wanted.begin() + at, moving.begin(), moving.end());
    if (wanted == target) {
      // In that order there already.
      std::move(done).Run(std::move(moved));
      return true;
    }
    if (!others.empty()) {
      first_after = at == others.size() || (placed > 0 && at == placed);
      first_beside = others[first_after ? at - 1 : at];
    } else if (!std::ranges::contains(target, moving.front())) {
      auto there = std::ranges::find_if(moving, [&](BrowserWindowInterface* tab) {
        return std::ranges::contains(target, tab);
      });
      first_beside = there != moving.end() ? *there : nullptr;
    }
  }

  static int last_request = 0;
  int request = 0;
  BrowserWindowInterface* previous = nullptr;
  for (BrowserWindowInterface* browser : moving) {
    // Each further tab goes right after the one before.
    BrowserWindowInterface* beside = previous ? previous : first_beside;
    const bool after = previous ? true : first_after;
    const bool to_new_window = new_window && !previous;
    if (!beside && !to_new_window) {
      previous = browser;
      continue;
    }
    content::WebContents* beside_contents = beside ? ContentsOf(beside) : nullptr;
    auto beside_host =
        beside_contents
            ? CefBrowserHostBase::GetBrowserForContents(beside_contents)
            : nullptr;
    base::ListValue arguments;
    arguments.Append(++last_request);
    arguments.Append(beside_host ? beside_host->GetIdentifier() : 0);
    arguments.Append(after);
    arguments.Append(to_new_window);
    if (!TellClient(ContentsOf(browser), "magnetite.tab-moved",
                    std::move(arguments))) {
      if (request == 0) {
        // A client that does not move tabs: Chromium's way.
        return false;
      }
      // The client moves none of the others either.
      break;
    }
    request = last_request;
    previous = browser;
  }
  if (request == 0 || request <= LastFinishedMove()) {
    // Nothing moved, or the client was done during the call.
    std::move(done).Run(std::move(moved));
    return true;
  }
  PendingMoves().push_back({request, std::move(moved), std::move(done)});
  CEF_POST_DELAYED_TASK(CEF_UIT,
                        base::BindOnce(
                            [](int request) {
                              TellTabChanges();
                              FinishMoves(request);
                            },
                            request),
                        base::Seconds(2).InMilliseconds());
  return true;
}

}  // namespace cef
