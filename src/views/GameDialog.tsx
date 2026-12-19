import { ModalRoot, Navigation } from "millennium";
import { useLayoutEffect, useRef } from "react";
import { C, PageStyle } from "../components/ui";
import { logFrontend } from "../utils/backend";
import { isGamepadUI, openModal } from "../utils/steam";
import CreamDeckPage from "./CreamDeckPage";

export const GAME_ROUTE = "/creamdeck/:appid";

// The page was laid out for a 1280x800 screen; the dialog keeps those proportions.
const WIDTH = 1040;
const HEIGHT = 680;

// Steam's dialog frame scrolls its content inside an area whose size depends on
// the window. The page scrolls by itself, so it takes exactly that area's size.
function useFit(width: number, height: number) {
  const ref = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const element = ref.current;
    const view = element?.ownerDocument.defaultView;
    if (!element || !view) return undefined;
    const pixels = (value: string) => parseFloat(value) || 0;
    const chain: HTMLElement[] = [];
    for (let node = element.parentElement; node && node !== element.ownerDocument.body; node = node.parentElement) chain.push(node);
    const scroller = chain.find(node => /auto|scroll/.test(view.getComputedStyle(node).overflowY));
    if (!described) {
      described = true;
      logFrontend("info", `Dialog layout ${view.innerWidth}x${view.innerHeight}: ` + chain.slice(0, 8).map(node => {
        const style = view.getComputedStyle(node);
        return `${String(node.className).slice(0, 80)} ${node.clientWidth}x${node.clientHeight} overflow=${style.overflowY}`
          + ` max=${style.maxWidth}/${style.maxHeight} min=${style.minWidth}/${style.minHeight} padding=${style.padding} display=${style.display}`;
      }).join(" <- "));
    }
    // The frame pads its content and paints itself in its own colours, with a strip
    // beside the close button. The page is the whole dialog: no padding, one colour.
    for (const node of chain) {
      const name = String(node.className);
      if (/ModalPosition|DialogContent|GenericDialog|PopupFullWindow/.test(name)) {
        node.style.setProperty("background", C.page, "important");
        node.style.setProperty("box-shadow", "none", "important");
      }
      if (/DialogContent/.test(name)) {
        node.style.setProperty("padding", "0", "important");
        node.style.setProperty("margin", "0", "important");
        node.style.setProperty("max-width", "none", "important");
        node.style.setProperty("border-radius", "0", "important");
      }
      if (/PopupFullWindow/.test(name)) break;
    }
    const fit = () => {
      element.style.width = `${width}px`;
      element.style.height = `${height}px`;
      if (!scroller) return;
      const style = view.getComputedStyle(scroller);
      const roomX = scroller.clientWidth - pixels(style.paddingLeft) - pixels(style.paddingRight);
      const roomY = scroller.clientHeight - pixels(style.paddingTop) - pixels(style.paddingBottom);
      if (roomX > 200) element.style.width = `${roomX}px`;
      if (roomY > 200) element.style.height = `${roomY}px`;
    };
    fit();
    view.addEventListener("resize", fit);
    return () => view.removeEventListener("resize", fit);
  }, [width, height]);
  return ref;
}

// The frame's layout is written to the log once, for bug reports.
let described = false;

function GameDialog({ appId, closeModal }: { appId: string; closeModal?: () => void }) {
  const ref = useFit(WIDTH, HEIGHT);
  return <ModalRoot closeModal={closeModal} bAllowFullSize className="cd-font">
    <PageStyle />
    <div ref={ref} style={{ position: "relative", width: WIDTH, maxWidth: "100%", height: HEIGHT,
      overflow: "hidden" }}>
      <CreamDeckPage appId={appId} embedded onClose={closeModal} />
    </div>
  </ModalRoot>;
}

/**
 * Show a game's CreamDeck page: a dialog in the desktop client, the full-page
 * route in Big Picture.
 */
export function openGamePage(appId: string | number) {
  try {
    if (isGamepadUI()) {
      Navigation.Navigate(`/creamdeck/${appId}`);
      try { Navigation.CloseSideMenus(); } catch { /* no side menu open */ }
      return;
    }
    openModal(<GameDialog appId={String(appId)} />, { width: WIDTH + 80, height: HEIGHT + 120 });
  } catch (error) {
    logFrontend("error", `Open the CreamDeck page of app ${appId}`, error);
  }
}
