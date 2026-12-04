// The non-visual half of @raycast/api: clipboard, storage, cache, preferences, app lookup and the
// window/feedback calls. Everything here is an async host call answered by Swift on the main actor.

import { hostCall } from "../host.js";
import { nestedEnums } from "./enums.generated.js";

const ToastStyle = nestedEnums.Toast.Style;

let boot = { environment: {}, preferences: {}, launchProps: {} };

export function configureSystem(info) {
  boot = { ...boot, ...info };
}

export function unsupported(what) {
  return Promise.reject(
    new Error(`${what} is not supported in Tinycast extensions yet. See docs/extensions.md.`),
  );
}

// ─── Clipboard ──────────────────────────────────────────────────────

export const Clipboard = {
  copy: (content, options) => hostCall("clipboard", "copy", [normalizeClipboardContent(content), options ?? {}]),
  paste: (content) => hostCall("clipboard", "paste", [normalizeClipboardContent(content)]),
  clear: () => hostCall("clipboard", "clear", []),
  read: (options) => hostCall("clipboard", "read", [options ?? {}]),
  readText: (options) => hostCall("clipboard", "readText", [options ?? {}]),
};

function normalizeClipboardContent(content) {
  if (content === null || content === undefined) return { text: "" };
  if (typeof content === "string") return { text: content };
  if (typeof content === "number") return { text: String(content) };
  return content;
}

// ─── LocalStorage ───────────────────────────────────────────────────

export const LocalStorage = {
  async getItem(key) {
    const value = await hostCall("storage", "get", [String(key)]);
    return value === null ? undefined : value;
  },
  setItem: (key, value) => hostCall("storage", "set", [String(key), value]),
  removeItem: (key) => hostCall("storage", "remove", [String(key)]),
  clear: () => hostCall("storage", "clear", []),
  allItems: () => hostCall("storage", "all", []),
};

// ─── Cache ──────────────────────────────────────────────────────────
// Raycast's Cache is synchronous. Swift hands the whole namespace over at construction and every
// mutation is fire-and-forget write-behind, so reads stay synchronous as the API promises.
// Capacity is UTF-8 bytes, least recently used out first, and clamped to Swift's own ceiling.

const defaultCacheCapacity = 10 * 1024 * 1024;

const cacheSubscribers = new Map();
let nextCacheSubscription = 1;

/// One entries map and byte count per namespace, so every instance of it sees the others' writes.
/// Subscribers stay per instance, as Raycast notifies only the instance that wrote.
const cacheNamespaces = new Map();

function cacheNamespace(namespace) {
  let shared = cacheNamespaces.get(namespace);
  if (!shared) {
    // A Map iterates in insertion order, so re-inserting on every touch keeps the oldest first.
    const entries = new Map(Object.entries(cacheSnapshot(namespace)));
    let size = 0;
    for (const [key, data] of entries) size += cacheEntrySize(key, data);
    shared = { entries, size };
    cacheNamespaces.set(namespace, shared);
  }
  return shared;
}

export class Cache {
  constructor(options = {}) {
    this.namespace = options.namespace ?? "default";
    this.capacity = Math.min(options.capacity ?? defaultCacheCapacity, defaultCacheCapacity);
    this._shared = cacheNamespace(this.namespace);
    this._subscribers = new Set();
    // `useCachedState` hands `cache.subscribe` straight to `useSyncExternalStore`, unbound — so every
    // method has to survive being detached from the instance.
    for (const method of ["has", "get", "set", "remove", "clear", "subscribe"]) {
      this[method] = Cache.prototype[method].bind(this);
    }
  }

  get isEmpty() {
    return this._entries.size === 0;
  }

  get _entries() {
    return this._shared.entries;
  }

  get _size() {
    return this._shared.size;
  }

  set _size(size) {
    this._shared.size = size;
  }

  has(key) {
    return this._entries.has(String(key));
  }

  get(key) {
    const name = String(key);
    const data = this._entries.get(name);
    if (data !== undefined) {
      this._entries.delete(name);
      this._entries.set(name, data);
    }
    return data;
  }

  set(key, data) {
    const name = String(key);
    const value = String(data);
    this._forget(name);
    const size = cacheEntrySize(name, value);
    // Evictions go out before the write, so Swift never sees the namespace over capacity.
    this._evict(this.capacity - size);
    this._entries.set(name, value);
    this._size += size;
    this._persist(name, value);
    this._notify(name, value);
  }

  remove(key) {
    const name = String(key);
    const existed = this._forget(name);
    if (existed) {
      this._persist(name, null);
      this._notify(name, undefined);
    }
    return existed;
  }

  clear(options = {}) {
    this._entries.clear();
    this._size = 0;
    hostCall("cache", "clear", [this.namespace]).catch(() => {});
    if (options.notifySubscribers !== false) this._notify(undefined, undefined);
  }

  subscribe(subscriber) {
    const id = nextCacheSubscription++;
    this._subscribers.add(subscriber);
    cacheSubscribers.set(id, { namespace: this.namespace, subscriber });
    return () => {
      this._subscribers.delete(subscriber);
      cacheSubscribers.delete(id);
    };
  }

  _forget(key) {
    const data = this._entries.get(key);
    if (data === undefined) return false;
    this._entries.delete(key);
    this._size -= cacheEntrySize(key, data);
    return true;
  }

  /// Drops the least recently used entries until at most `budget` bytes remain.
  _evict(budget) {
    for (const [key, data] of this._entries) {
      if (this._size <= budget) return;
      this._entries.delete(key);
      this._size -= cacheEntrySize(key, data);
      this._persist(key, null);
    }
  }

  _persist(key, value) {
    hostCall("cache", "set", [this.namespace, key, value]).catch(() => {});
  }

  _notify(key, data) {
    for (const subscriber of this._subscribers) {
      try {
        subscriber(key, data);
      } catch {
        // A throwing subscriber must not break the write that triggered it.
      }
    }
  }
}

/// What Swift counts: a lone surrogate becomes U+FFFD there, which is also 3 bytes.
function cacheEntrySize(key, data) {
  return utf8Length(key) + utf8Length(data);
}

function utf8Length(text) {
  let bytes = 0;
  for (let index = 0; index < text.length; index++) {
    const unit = text.charCodeAt(index);
    if (unit < 0x80) bytes += 1;
    else if (unit < 0x800) bytes += 2;
    else if (unit >= 0xd800 && unit < 0xdc00 && isLowSurrogate(text.charCodeAt(index + 1))) {
      bytes += 4;
      index++;
    } else bytes += 3;
  }
  return bytes;
}

function isLowSurrogate(unit) {
  return unit >= 0xdc00 && unit < 0xe000;
}

/// Swift installs the initial contents of every cache namespace at boot; a namespace first touched
/// later starts empty and fills as the extension writes to it.
function cacheSnapshot(namespace) {
  return boot.caches?.[namespace] ?? {};
}

// ─── Form values ────────────────────────────────────────────────────

export function storedFormValue(id) {
  const json = boot.formValues?.[id];
  if (json === undefined) return undefined;
  try {
    return JSON.parse(json);
  } catch {
    return undefined;
  }
}

export function storeFormValues(values) {
  if (Object.keys(values).length === 0) return;
  boot = { ...boot, formValues: { ...boot.formValues, ...values } };
  hostCall("form", "store", [boot.environment?.commandName ?? "", values]).catch(() => {});
}

// ─── Preferences & environment ──────────────────────────────────────

export function getPreferenceValues() {
  return { ...boot.preferences };
}

export const environment = new Proxy(
  {},
  {
    get(_target, key) {
      if (key === "canAccess") return () => false;
      return boot.environment?.[key];
    },
    has: (_target, key) => key in (boot.environment ?? {}),
    ownKeys: () => Object.keys(boot.environment ?? {}),
    getOwnPropertyDescriptor: () => ({ enumerable: true, configurable: true }),
  },
);

export function openExtensionPreferences() {
  return hostCall("window", "openPreferences", ["extension"]);
}

export function openCommandPreferences() {
  return hostCall("window", "openPreferences", ["command"]);
}

// ─── Window / navigation control ────────────────────────────────────

export function closeMainWindow(options = {}) {
  return hostCall("window", "close", [options]);
}

export function popToRoot(options = {}) {
  return hostCall("window", "popToRoot", [options]);
}

export function clearSearchBar(options = {}) {
  return hostCall("window", "clearSearchBar", [options]);
}

// ─── Applications & files ───────────────────────────────────────────

export function open(target, application) {
  const app = typeof application === "string" ? application : application?.bundleId ?? application?.path;
  return hostCall("system", "open", [String(target), app ?? null]);
}

/// Raycast shows an app picker for Action.OpenWith; Swift resolves the candidates and presents them.
export function openWith(path) {
  return hostCall("system", "openWith", [String(path)]);
}

export function trash(paths) {
  return hostCall("system", "trash", [(Array.isArray(paths) ? paths : [paths]).map(String)]);
}

export function showInFinder(path) {
  return hostCall("system", "showInFinder", [String(path)]);
}

export function getApplications(path) {
  return hostCall("system", "applications", [path ? String(path) : null]);
}

export function getDefaultApplication(path) {
  return hostCall("system", "defaultApplication", [String(path)]);
}

export function getFrontmostApplication() {
  return hostCall("system", "frontmostApplication", []);
}

export function getSelectedText() {
  return hostCall("system", "selectedText", []);
}

export function getSelectedFinderItems() {
  return hostCall("system", "selectedFinderItems", []);
}

export function captureException(error) {
  console.error(error instanceof Error ? error.stack || error.message : String(error));
}

export function launchCommand(options) {
  return hostCall("system", "launchCommand", [options]);
}

export function updateCommandMetadata(metadata) {
  return hostCall("system", "updateCommandMetadata", [metadata]);
}

export function getFrontmostBrowserTab() {
  return unsupported("getFrontmostBrowserTab");
}

// ─── Feedback ───────────────────────────────────────────────────────

export class Toast {
  constructor(options = {}) {
    this._id = null;
    this._options = {
      style: options.style ?? ToastStyle.Success,
      title: options.title ?? "",
      message: options.message,
      primaryAction: options.primaryAction,
      secondaryAction: options.secondaryAction,
    };
  }

  get style() {
    return this._options.style;
  }
  set style(value) {
    this._options.style = value;
    this._sync();
  }
  get title() {
    return this._options.title;
  }
  set title(value) {
    this._options.title = value;
    this._sync();
  }
  get message() {
    return this._options.message;
  }
  set message(value) {
    this._options.message = value;
    this._sync();
  }
  get primaryAction() {
    return this._options.primaryAction;
  }
  set primaryAction(value) {
    this._options.primaryAction = value;
    this._sync();
  }
  get secondaryAction() {
    return this._options.secondaryAction;
  }
  set secondaryAction(value) {
    this._options.secondaryAction = value;
    this._sync();
  }

  async show() {
    this._id = await hostCall("feedback", "showToast", [this._serialize()]);
    return this;
  }

  async hide() {
    if (this._id === null) return;
    await hostCall("feedback", "hideToast", [this._id]);
    this._id = null;
  }

  _sync() {
    if (this._id === null) return;
    hostCall("feedback", "updateToast", [this._id, this._serialize()]).catch(() => {});
  }

  /// Toast actions carry callbacks, which can't cross the bridge. Register them locally and send only
  /// the titles plus a token Swift echoes back through `runToastAction`.
  _serialize() {
    const encode = (action, slotName) => {
      if (!action) return null;
      const token = `${this._token()}:${slotName}`;
      toastActions.set(token, action.onAction);
      return { title: action.title, shortcut: action.shortcut, token };
    };
    return {
      style: this._options.style,
      title: this._options.title,
      message: this._options.message,
      primaryAction: encode(this._options.primaryAction, "primary"),
      secondaryAction: encode(this._options.secondaryAction, "secondary"),
    };
  }

  _token() {
    if (!this._tokenBase) this._tokenBase = `toast-${nextToastToken++}`;
    return this._tokenBase;
  }
}

Toast.Style = ToastStyle;

let nextToastToken = 1;
const toastActions = new Map();

export function runToastAction(token) {
  const handler = toastActions.get(token);
  if (!handler) return;
  // Raycast hands the live Toast to the callback; the shim passes the token holder's own toast.
  handler({ hide: () => {} });
}

export async function showToast(optionsOrStyle, title, message) {
  const options =
    typeof optionsOrStyle === "object" && optionsOrStyle !== null
      ? optionsOrStyle
      : { style: optionsOrStyle, title, message };
  const toast = new Toast(options);
  await toast.show();
  return toast;
}

export function showHUD(title, options = {}) {
  return hostCall("feedback", "showHUD", [String(title), options]);
}

export function confirmAlert(options = {}) {
  return hostCall("feedback", "confirmAlert", [
    {
      title: options.title,
      message: options.message,
      icon: options.icon,
      primaryAction: options.primaryAction ? { title: options.primaryAction.title, style: options.primaryAction.style } : null,
      dismissAction: options.dismissAction ? { title: options.dismissAction.title, style: options.dismissAction.style } : null,
      rememberUserChoice: !!options.rememberUserChoice,
    },
  ]).then((confirmed) => {
    if (confirmed) options.primaryAction?.onAction?.();
    else options.dismissAction?.onAction?.();
    return confirmed;
  });
}

// ─── Deprecated aliases still used by older extensions ──────────────

export const copyTextToClipboard = Clipboard.copy;
export const pasteText = Clipboard.paste;
export const clearClipboard = Clipboard.clear;
export const getLocalStorageItem = LocalStorage.getItem;
export const setLocalStorageItem = LocalStorage.setItem;
export const removeLocalStorageItem = LocalStorage.removeItem;
export const allLocalStorageItems = LocalStorage.allItems;
export const clearLocalStorage = LocalStorage.clear;
export const randomId = () => `${Date.now().toString(36)}${Math.floor(Math.random() * 1e9).toString(36)}`;
