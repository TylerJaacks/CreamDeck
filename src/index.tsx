import { definePlugin, routerHook, useParams } from "millennium";
import type { ComponentType } from "react";

import contextMenuPatch, { findLibraryContextMenu } from "./patch";
import CreamDeckPage from "./views/CreamDeckPage";
import { GAME_ROUTE } from "./views/GameDialog";
import { refreshUpdate } from "./hooks/useUpdateInfo";
import { logFrontend } from "./utils/backend";
import { isGamepadUI } from "./utils/steam";
import QuickAccessPanel, { PanelTitle, PluginIcon } from "./views/QuickAccessPanel";

// Big Picture shows a game's page as a full-page route. The desktop client
// opens the same page as a dialog instead (see views/GameDialog.tsx).
function GameRoute() {
  // The route params subscribe to navigation, so going from one game's page straight to
  // another's re-renders here; the key then remounts the page with fresh state.
  const params = useParams<{ appid?: string }>();
  const appId = params?.appid ?? window.location.pathname.match(/\/creamdeck\/(\d+)/)?.[1];
  return <CreamDeckPage key={appId} appId={appId ?? null} />;
}

// Steam loads the library's code after the plugin starts, so the game context menu
// may not exist yet: keep looking for a while. Millennium may also run the plugin's
// entry more than once; everything here is set up only once.
const MENU_ATTEMPTS = 120;
let menuPatch: { unpatch: () => void } | undefined;
let menuTimer: ReturnType<typeof setTimeout> | undefined;
let started = false;

function patchContextMenu(attempt = 1) {
  menuTimer = undefined;
  if (menuPatch || !started) return;
  try {
    const LibraryContextMenu = findLibraryContextMenu();
    if (LibraryContextMenu) {
      menuPatch = contextMenuPatch(LibraryContextMenu);
      if (attempt > 1) logFrontend("info", `Game context menu found on attempt ${attempt}`);
      return;
    }
  } catch (error) {
    logFrontend("error", "Patch the game context menu", error);
    return;
  }
  if (attempt >= MENU_ATTEMPTS) {
    logFrontend("warning", "Game context menu not found; the CreamDeck menu entry is unavailable");
    return;
  }
  // Quick at first, then every few seconds: about five minutes in all.
  menuTimer = setTimeout(() => patchContextMenu(attempt + 1), attempt < 20 ? 500 : 3000);
}

function addRoute(path: string, component: ComponentType, exact: boolean) {
  try {
    routerHook.addRoute(path, component, { exact });
  } catch (error) {
    logFrontend("error", `Add route ${path}`, error);
  }
}

export default definePlugin(() => {
  if (!started) {
    started = true;
    // Start following Steam's UI mode, so the first click already knows it.
    isGamepadUI();
    patchContextMenu();
    void refreshUpdate();
    addRoute(GAME_ROUTE, GameRoute, false);
  }

  const plugin = {
    title: "CreamDeck",
    titleView: <PanelTitle />,
    content: <QuickAccessPanel />,
    icon: <PluginIcon />,
    onDismount() {
      started = false;
      if (menuTimer) clearTimeout(menuTimer);
      menuTimer = undefined;
      try { routerHook.removeRoute(GAME_ROUTE); } catch { /* never added */ }
      menuPatch?.unpatch();
      menuPatch = undefined;
    },
  };
  return plugin;
});
