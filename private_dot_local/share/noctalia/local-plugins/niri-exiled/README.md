# niri-exiled (`potato/niri-exiled`)

Noctalia Shell (`plugin_api = 10`) status widget, attached control panel, and background polling service for **niri-exiled** (Path of Exile 2 Wayland overlay on Niri).

## Features

- **Background service (`potato/niri-exiled:service`)**: polls `niri-exiled ctl status` on a configurable interval (`refresh_interval`, default `5s`) and handles service lifecycle and overlay control actions cleanly, treating a stopped daemon without errors.
- **Bar widget (`potato/niri-exiled:status`)**:
  - `diamond` icon that reflects live state: dim (`on_surface_variant`) when stopped, normal (`on_surface`) when running, and accented (`tertiary` / `primary` + status dot) when Path of Exile 2 is detected or focused.
  - Optional league badge (`show_league`, default `true`) when running.
  - Rich tooltip with service state, PoE2 detection, league, key injector, and `clipboardWatch` status.
  - **Left-click** toggles the attached popup panel; **Right-click** opens Settings directly (or starts the service if stopped).
- **Popup panel (`potato/niri-exiled:panel`)**:
  - Status banner (`Stopped` / `Running` / `PoE2 Active` / `PoE2 Focused`) and live readouts for League, Key Injector, ClipboardWatch, and Overlay Host / trade2 cookies.
  - One-click controls: **Start / Stop / Restart**, **Settings**, **Trade2 Browser**, **Toggle Overlay**, and **Refresh**.

## Local Installation

Symlink this directory into Noctalia's local plugins folder:

```bash
ln -sfn /home/potato/Developer/niri-exiled/noctalia-plugin \
  ~/.local/share/noctalia/local-plugins/niri-exiled
```

Validate the plugin manifest, settings, and translations with:

```bash
noctalia plugins lint /home/potato/Developer/niri-exiled/noctalia-plugin
```
