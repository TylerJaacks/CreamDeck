// What differs between the desktop Steam client and Big Picture: how a page is
// shown, how a link opens and whether controller hints make sense.

import { EUIMode, Navigation, showModal } from "millennium";
import { useSyncExternalStore } from "react";
import type { ReactNode } from "react";

let gamepad = false;
const listeners = new Set<() => void>();

function setMode(mode: EUIMode) {
  const next = mode === EUIMode.GamePad;
  if (next === gamepad) return;
  gamepad = next;
  listeners.forEach(listener => listener());
}

let watching = false;
function watch() {
  if (watching) return;
  watching = true;
  try {
    // Calls back with the current mode right away, then on every switch.
    SteamClient.UI.RegisterForUIModeChanged(setMode);
    void SteamClient.UI.GetUIMode().then(setMode).catch(() => undefined);
  } catch {
    // Without the UI interface this is the desktop client.
  }
}

/** Whether Steam is in Big Picture (controller) mode right now. */
export function isGamepadUI(): boolean {
  watch();
  return gamepad;
}

/** True in Big Picture mode, where controller hints and full-page routes apply. */
export function useGamepadUI(): boolean {
  watch();
  return useSyncExternalStore(listener => { listeners.add(listener); return () => { listeners.delete(listener); }; },
    () => gamepad);
}

// The desktop client's main window: dialogs belong to it. The library's own
// lookup only knows Big Picture's window, so it is found here.
function mainWindow(): Window {
  try {
    const popups = (window as unknown as { g_PopupManager?: { GetExistingPopup?(name: string): any } }).g_PopupManager;
    const found = popups?.GetExistingPopup?.("SP Desktop_uid0")?.m_popup?.window
      ?? popups?.GetExistingPopup?.("SP BPM_uid0")?.m_popup?.window;
    if (found) return found as Window;
  } catch { /* fall through */ }
  return window;
}

/**
 * Open a dialog. The desktop client shows it as its own window, so it gets a
 * title and, for large content, a size.
 */
export function openModal(modal: ReactNode, size?: { width: number; height: number }) {
  return showModal(modal, mainWindow(), { strTitle: "CreamDeck", bHideMainWindowForPopouts: false,
    popupWidth: size?.width, popupHeight: size?.height });
}

/** Open a web page: the system browser on the desktop, Steam's own in Big Picture. */
export function openLink(url: string) {
  try {
    if (isGamepadUI()) Navigation.NavigateToExternalWeb(url);
    else SteamClient.System.OpenInSystemBrowser(url);
  } catch {
    try { Navigation.NavigateToExternalWeb(url); } catch { /* nowhere to open it */ }
  }
}

/** Let the user choose a folder; undefined when the dialog is closed. */
export async function pickFolder(start: string, title: string): Promise<string | undefined> {
  try {
    const picked = await SteamClient.System.OpenFileDialog({ bChooseDirectory: true, strInitialFile: start, strTitle: title });
    return typeof picked === "string" && picked ? picked : undefined;
  } catch {
    return undefined; // Closing the dialog is not an error.
  }
}
