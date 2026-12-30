# ExpressLRS TX15 Configurator (EdgeTX)

A modern, touch-friendly **ExpressLRS Configurator Lua script** designed for **480×320 color-screen EdgeTX radios** (tuned for the **RadioMaster TX15**).

Built to bring a clean, desktop-style configurator experience directly to your radio — featuring a **live LQ/RSSI signal dashboard**, **dedicated WiFi & VTX Admin tabs**, **mandatory confirmation modals**, and **safe radio stick navigation**.

<p align="center"> <img src="images/elrs-dashboard.jpg" alt="ExpressLRS TX15 Dashboard" width="75%"> </p>

---

## Key Features

* **Live RF Dashboard (`Tableau`):**
  * Real-time **Link Quality (`LQ`)**, **RSSI (`dBm`)**, **TX Power (`mW`)**, and **Battery** cards.
  * Live **LQ / RSSI signal graph** (`SIGNAL LIVE`) with connection status indicator.
  * One-tap quick shortcuts to **RF Settings**, **VTX Admin**, **WiFi TX/RX**, and **Bind**.
* **Complete CRSF Configuration:**
  * **Module TX:** RF Band, Packet Rate, Telemetry Ratio, Switch Mode, Link Mode, Model Match, and more.
  * **TX Power:** Max Power, Dynamic Power, and Cooling Fan Threshold.
  * **VTX Admin:** Band/Enable, Channel, Power Level, Pitmode, and `[ Send VTx ]` command.
  * **Dedicated WiFi Tab:** Direct buttons for `[ Enable WiFi ]`, `[ Enable Rx WiFi ]`, `[ Enable Backpack WiFi ]`, and `[ Enable VRx WiFi ]`.
  * **Backpack:** Backpack toggle, DVR recording triggers/delays, and Head Tracking (`HT Enable`).
  * **CRSF Devices (`Appareils`):** Detect and switch between connected CRSF devices (TX module, RX receiver, Flight Controller).
* **Triple Input Support (Touch + Scroll Wheel + Radio Sticks):**
  * Full touchscreen support, rotary encoder support, and optional **radio stick navigation** (`Ele`, `Ail`, `Rud` — never `Thr`).
  * Built-in **Betaflight Stick Command protection**: stick navigation automatically locks if the FC is armed, if the throttle stick is not all the way down, or if more than one stick axis is deflected at the same time.
* **Safety-First Confirmation Modals:**
  * **Zero silent CRSF writes:** every toggle, choice selection, numeric edit, and CRSF command (`Bind`, `Enable WiFi`, etc.) requires explicit user confirmation (`Old --> New`) with **`Cancel`** focused by default to prevent accidental changes.

---

## Screenshots

| Live Dashboard (`Tableau`) | Module TX (`RF Settings`) |
| :---: | :---: |
| ![Dashboard](images/elrs-dashboard.jpg) | ![Module TX](images/elrs-module-tx.jpg) |

| TX Power | VTX Admin |
| :---: | :---: |
| ![TX Power](images/elrs-tx-power.jpg) | ![VTX Admin](images/elrs-vtx-admin.jpg) |

| WiFi Connectivity | Backpack |
| :---: | :---: |
| ![WiFi](images/elrs-wifi.jpg) | ![Backpack](images/elrs-backpack.jpg) |

| CRSF Devices (`Appareils`) |
| :---: |
| ![CRSF Devices](images/elrs-devices.jpg) |

---

## Requirements

* **Radio:** EdgeTX color-screen radio with **480×320** display (e.g., **RadioMaster TX15**).
* **Firmware:** EdgeTX 2.10+ / 2.11+ / 2.12+ / 3.0+.
* **RF System:** ExpressLRS internal or external TX module (CRSF protocol).

---

## Installation & Updating

> \[!IMPORTANT\] **Delete old `.luac` files before installing or updating!** EdgeTX compiles `.lua` scripts into `.luac` bytecode files on your SD card. If you do not delete the old `.luac` files, your radio will keep running the outdated cached version instead of the new script.

1. Connect your radio to your computer in **USB Storage (SD)** mode (or remove the SD card).
2. **Delete existing compiled `.luac` files** from your SD card:
   * Delete `/SCRIPTS/TOOLS/ExpressLRS/main.luac`
   * Delete any `.luac` files inside `/SCRIPTS/TOOLS/ExpressLRS/ui/` (such as `touch_cfg.luac` and `theme.luac`).
3. Download the latest release ZIP and **extract it directly to the root of your SD card**, overwriting existing files (`SCRIPTS/` and `WIDGETS/`).
4. Safely eject the SD card / disconnect USB.
5. On your radio, open **`SYS` → `Tools` → `ExpressLRS Config`**.

---

## Stick Navigation Controls

Stick navigation works independently of your radio mode (Mode 1–4) using logical axes (`Ele`, `Ail`, `Rud`) and **never uses Throttle (`Thr`)**.

| Context | Pitch (`Ele` Up / Down) | Roll (`Ail` Left / Right) | Yaw (`Rud` Left / Right) |
| :--- | :--- | :--- | :--- |
| **Menus & Parameters** | Move cursor up / down (auto-scroll) | **Right:** Select / Edit — **Left:** Back | Previous / Next tab |
| **Numeric Editor** | Coarse step (`+big` / `-big`) | Fine step (`-1` / `+1`, faster at full throw) | **Right:** Apply — **Left:** Cancel |
| **Choice Grids & Modals** | Select option / button | **Right:** Confirm — **Left:** Cancel | **Right:** Confirm — **Left:** Cancel |

> \[!WARNING\] **Throttle must be all the way down** for stick navigation to be active. Moving the sticks while armed or deflecting two axes simultaneously automatically locks stick navigation to prevent triggering native Betaflight stick commands.

---

## Troubleshooting

* **Script still shows the old version after updating:** Make sure you deleted `/SCRIPTS/TOOLS/ExpressLRS/main.luac` and all `.luac` files inside `/SCRIPTS/TOOLS/ExpressLRS/ui/`.
* **`Baissez gaz (sticks bloques)` warning in the header:** Lower your throttle stick all the way down to unlock stick navigation (touchscreen and scroll wheel remain active at all times).
* **No parameters loading / `Waiting`:** Check that your internal or external RF module is set to **CRSF** in your EdgeTX Model Setup and that ExpressLRS is powered on.

---

## Credits

Based on the official [ExpressLRS](https://github.com/ExpressLRS/ExpressLRS) Lua script ecosystem, redesigned and optimized for 480×320 touchscreen EdgeTX radios.