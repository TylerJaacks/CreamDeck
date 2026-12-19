# CreamDeck

English | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md)

![CreamDeck](docs/cover.png)

[![Release](https://img.shields.io/github/v/release/Qiming-Liu/CreamDeck?label=release)](https://github.com/Qiming-Liu/CreamDeck/releases/latest)
[![License: GPL 3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](./LICENSE)

A [Millennium](https://steambrew.app/) plugin for managing Steam DLC unlockers
in the desktop Steam client, using **SmokeAPI** and **CreamAPI**. It is a port of
the Decky Loader plugin of the same name. Works with Windows games: natively on
Windows, and through Proton on Linux; native Linux games are not supported.

## Installation

You need [Millennium](https://steambrew.app/) installed in Steam, plus Node 20+
and pnpm to build the plugin:

```sh
pnpm install
pnpm run deploy   # builds and installs into Millennium's plugins folder
```

Then restart Steam and enable **CreamDeck** in Millennium's plugin settings.
`pnpm run build` only writes `build/creamdeck.star`, and `pnpm run dev` rebuilds
on every change.

## Development

- `src/`: the React frontend (`millennium` module).
- `backend/`: the LuaJIT backend. The frontend reaches it through one function,
  `creamdeck_rpc`, which exchanges JSON.
- `pnpm run typecheck`, `pnpm test`: type-check, and the tooling and backend
  tests. The backend tests run the Lua code in [Neovim](https://neovim.io/)
  (`nvim` must be on the PATH), with stand-ins for Millennium's modules.

## Using the plugin

Open **CreamDeck** from an installed game's library context menu.

The page opens as a dialog in the desktop client and as a full page in Big
Picture. Its sidebar shows the game, its Proton version (Linux) and install status. The page
has four tabs:

1. **DLC**: search and select DLC, then install or apply the changes from the
   bar at the bottom (**X** applies, **Y** discards on a controller in Big Picture). On a
   first install, DLC with separate files start switched off.
2. **Install**: choose the install location, unlocker and install method.
   The folder must contain `steam_api.dll` or `steam_api64.dll`. If automatic
   detection misses it, choose **Change** and enter its path relative to the
   game installation. On Linux, the Proton launch option row shows what Steam
   has, with this plugin's own item in blue.
3. **Maintenance**: see how each installed file will be handled, then
   uninstall. Files changed by a game update or another tool are kept.
4. **About**: version, update notice, feedback QR code, credits and the shared
   log (export it and attach the file when reporting a problem).

On Linux, games that don't run with Proton show a single "Not supported" page.

The plugin's panel in Millennium shows how to open a game's page and lists games with an
unlocker. A game that Steam has uninstalled is marked **No longer in the
library**; **Remove** clears its record and, when the folder it left behind can
be identified, the unlocker files still in it.

New installations default to **CreamAPI + direct replacement**. Uninstall
first to change the unlocker or install method; the DLC selection is kept for
the next install.

![CreamDeck game page](docs/screenshot.png)

![CreamDeck install settings with CreamAPI and a proxy DLL](docs/installation.png)

## Important notes

- Unlockers do **not** download DLC files. Required content must already be
  installed; enabling missing content can cause crashes. **Has separate files**
  marks DLC with its own Steam depot.
- On Windows a proxy DLL loads by itself. Under Proton, proxy mode requires
  `WINEDLLOVERRIDES="version=n,b" %command%` when using
  `version.dll`. CreamDeck adds it after a proxy install and the Proton launch
  option switch manages it while preserving other launch options. If DLC stays
  locked, check the switch and restart the game.
- Steam's **Verify integrity** restores DLLs replaced by direct installation.
  Reinstall afterward, or use proxy mode.
- If files need repair, open **Maintenance** before reinstalling. A failed
  catalog refresh keeps cached DLC data and leaves Maintenance available.

## Special thanks

- [CreamDeck](https://github.com/Qiming-Liu/CreamDeck) by Qiming-Liu, the Decky
  Loader plugin this is a port of.
- [CreamInstaller](https://github.com/FroggMaster/CreamInstaller) for the original
  DLC selection and installation workflow and bundled unlocker resources.
- **CreamAPI** by deadmau5 and **SmokeAPI** by [acidicoala](https://github.com/acidicoala).

## License

GPL-3.0. Bundled unlocker resources retain their respective licenses.
