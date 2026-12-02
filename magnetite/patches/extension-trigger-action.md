# extension-trigger-action

DevTools' `Extensions.triggerAction` answers an error for an extension that the tab's browser has no action for, such as one that is not loaded. Chromium dereferenced a null pointer there and ended the whole program; Magnetite opens every extension popup through this call. A change to Chromium (`patch/patches/magnetite_extension_trigger_action.patch`, added by this change). The same code on every platform. Tried on macOS on Apple silicon with an id that is not loaded; not tried on Linux or Windows.
