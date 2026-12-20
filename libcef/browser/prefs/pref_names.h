// Copyright (c) 2025 The Chromium Embedded Framework Authors. All rights
// reserved. Use of this source code is governed by a BSD-style license that can
// be found in the LICENSE file.

#ifndef CEF_LIBCEF_BROWSER_PREFS_PREF_NAMES_H_
#define CEF_LIBCEF_BROWSER_PREFS_PREF_NAMES_H_

namespace cef::prefs {

// If false, return nullptr from ProfileImpl::GetStorageNotificationService.
// QuotaManager and the rest of the storage layer will have no connection to the
// Chrome layer for UI purposes.
inline constexpr char kEnableStorageNotificationService[] =
    "cef.storage_notification_service_enabled";

// Magnetite: whether websites in this profile get protection against
// fingerprinting (third_party/blink/renderer/platform/magnetite). Read when
// one of the profile's renderer processes starts, so a client sets it before
// it creates the first browser of a request context. Off unless set.
inline constexpr char kMagnetiteFingerprintProtection[] =
    "magnetite.fingerprint_protection";

// Magnetite: whether the floating popups of extensions in this profile open
// at the upper right corner of their page's window instead of its upper left
// one: the side of the client's own controls (extension_popup.cc). Read
// when a popup opens. Left unless set.
inline constexpr char kMagnetiteExtensionPopupsAtRight[] =
    "magnetite.extension_popups_at_right";

}  // namespace cef::prefs

#endif  // CEF_LIBCEF_BROWSER_PREFS_PREF_NAMES_H_
