#!/usr/bin/env python3
"""Probe wireless peripheral batteries and emit a single JSON snapshot to stdout.

Supported devices:
- Rapoo VT7 Max mouse (24ae:1416 receiver / 24ae:4616 cable): passive 19-byte
  HID Report 0x07 on FF00:0002, with disk cache so asleep readings persist.
- HyperX Cloud III S Wireless headset (03f0:02cc / 03f0:06be): direct hidraw
  queries (0x02 connected, 0x06 battery, 0x48 charge state, 0x04 mute).
- Bluetooth peripherals via BlueZ D-Bus (Buds 3 Pro battery, Keychron K8 Pro
  connection status, and any BT keyboard/mouse/headset that exposes Battery1).
"""

import concurrent.futures
import glob
import json
import os
import re
import select
import sys
import time

CACHE_PATH = os.path.expanduser("~/.cache/noctalia/peripheral-battery-cache.json")
RAPOO_HID_RE = re.compile(r"24AE:0000(1416|4616)", re.IGNORECASE)
HYPERX_HID_RE = re.compile(r"03F0:0000(02CC|06BE)", re.IGNORECASE)


def load_cache():
    try:
        with open(CACHE_PATH, "r", encoding="utf-8") as fh:
            data = json.load(fh)
            return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_cache(data):
    try:
        os.makedirs(os.path.dirname(CACHE_PATH), exist_ok=True)
        tmp = CACHE_PATH + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh)
        os.replace(tmp, CACHE_PATH)
    except OSError:
        pass


def find_rapoo_hidraw():
    for path in sorted(glob.glob("/sys/class/hidraw/hidraw*")):
        try:
            uevent = open(path + "/device/uevent", "r", encoding="utf-8", errors="ignore").read()
            if not RAPOO_HID_RE.search(uevent):
                continue
            desc = open(path + "/device/report_descriptor", "rb").read()
            if b"\x06\x00\xff" in desc and b"\x85\x07" in desc:
                return "/dev/" + os.path.basename(path)
        except OSError:
            continue
    return None


def probe_mouse(listen_secs=9.0):
    cache = load_cache()
    cached = cache.get("mouse") if isinstance(cache.get("mouse"), dict) else None
    dev = find_rapoo_hidraw()
    if not dev:
        return {
            "name": "Rapoo VT7 Max",
            "present": False,
            "connected": False,
            "asleep": False,
            "battery": cached.get("battery") if cached else None,
            "charging": False,
            "dpi": cached.get("dpi") if cached else None,
            "last_seen": cached.get("last_seen", 0) if cached else 0,
        }

    try:
        fd = os.open(dev, os.O_RDONLY | os.O_NONBLOCK)
    except OSError as exc:
        return {
            "name": "Rapoo VT7 Max",
            "present": True,
            "connected": False,
            "asleep": False,
            "battery": cached.get("battery") if cached else None,
            "charging": False,
            "dpi": cached.get("dpi") if cached else None,
            "last_seen": cached.get("last_seen", 0) if cached else 0,
            "error": str(exc),
        }

    try:
        end = time.monotonic() + listen_secs
        while time.monotonic() < end:
            r, _, _ = select.select([fd], [], [], max(0.05, end - time.monotonic()))
            if not r:
                continue
            data = os.read(fd, 512)
            if len(data) == 19 and data[0] == 0x07 and data[7] <= 2 and 1 <= data[8] <= 100:
                pct = int(data[8])
                charging = data[7] == 2
                dpi = int.from_bytes(data[3:5], "little")
                now = int(time.time())
                result = {
                    "name": "Rapoo VT7 Max",
                    "present": True,
                    "connected": True,
                    "asleep": False,
                    "battery": pct,
                    "charging": charging,
                    "dpi": dpi,
                    "last_seen": now,
                }
                cache["mouse"] = {"battery": pct, "charging": charging, "dpi": dpi, "last_seen": now}
                save_cache(cache)
                return result
    except OSError:
        pass
    finally:
        os.close(fd)

    # No report within listen_secs: mouse is likely asleep; keep last cached reading
    return {
        "name": "Rapoo VT7 Max",
        "present": True,
        "connected": cached is not None,
        "asleep": True,
        "battery": cached.get("battery") if cached else None,
        "charging": bool(cached.get("charging", False)) if cached else False,
        "dpi": cached.get("dpi") if cached else None,
        "last_seen": cached.get("last_seen", 0) if cached else 0,
    }


def _hyperx_query(fd, cmd_id, timeout=0.35):
    pkt = bytes([0x0C, 0x02, 0x03, 0x01, 0x00, cmd_id]) + bytes(58)
    while select.select([fd], [], [], 0)[0]:
        os.read(fd, 256)
    os.write(fd, pkt)
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        r, _, _ = select.select([fd], [], [], max(0.02, deadline - time.monotonic()))
        if not r:
            break
        data = os.read(fd, 256)
        if len(data) >= 7 and data[0] == 0x0C and data[5] == cmd_id and data[6] != 0xFF:
            return data
    return None


def probe_headset():
    devs = []
    for path in sorted(glob.glob("/sys/class/hidraw/hidraw*")):
        try:
            uevent = open(path + "/device/uevent", "r", encoding="utf-8", errors="ignore").read()
            if HYPERX_HID_RE.search(uevent):
                devs.append("/dev/" + os.path.basename(path))
        except OSError:
            continue

    if not devs:
        return {
            "name": "HyperX Cloud III S",
            "present": False,
            "connected": False,
            "battery": None,
            "charging": False,
            "muted": False,
        }

    for dev in devs:
        try:
            fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
        except OSError:
            continue
        try:
            conn = _hyperx_query(fd, 0x02)
            if conn is None:
                continue
            connected = conn[6] == 2
            if not connected:
                return {
                    "name": "HyperX Cloud III S",
                    "present": True,
                    "connected": False,
                    "battery": None,
                    "charging": False,
                    "muted": False,
                }
            batt_pkt = _hyperx_query(fd, 0x06)
            chg_pkt = _hyperx_query(fd, 0x48)
            mute_pkt = _hyperx_query(fd, 0x04)
            pct = int(batt_pkt[6]) if batt_pkt is not None and batt_pkt[6] <= 100 else None
            charging = bool(chg_pkt is not None and chg_pkt[6] in (1, 2))
            muted = bool(mute_pkt is not None and mute_pkt[6] == 1)
            return {
                "name": "HyperX Cloud III S",
                "present": True,
                "connected": True,
                "battery": pct,
                "charging": charging,
                "muted": muted,
            }
        except OSError:
            continue
        finally:
            os.close(fd)

    return {
        "name": "HyperX Cloud III S",
        "present": True,
        "connected": False,
        "battery": None,
        "charging": False,
        "muted": False,
    }


def probe_bluetooth():
    keyboard = None
    earbuds = None
    try:
        import dbus

        bus = dbus.SystemBus()
        mgr = dbus.Interface(bus.get_object("org.bluez", "/"), "org.freedesktop.DBus.ObjectManager")
        objs = mgr.GetManagedObjects()
        for _path, ifaces in objs.items():
            dev = ifaces.get("org.bluez.Device1")
            if not dev:
                continue
            name = str(dev.get("Name") or dev.get("Alias") or "")
            connected = bool(dev.get("Connected", False))
            icon = str(dev.get("Icon") or "")
            batt_iface = ifaces.get("org.bluez.Battery1")
            pct = int(batt_iface["Percentage"]) if batt_iface and "Percentage" in batt_iface else None

            low = name.lower()
            if "keychron" in low or icon == "input-keyboard":
                keyboard = {
                    "name": name or "Keyboard",
                    "present": True,
                    "connected": connected,
                    "battery": pct,
                    "charging": False,
                    "is_k8_pro": "k8 pro" in low,
                }
            elif "buds" in low or (connected and icon in ("audio-headset", "audio-headphones") and pct is not None):
                earbuds = {
                    "name": name,
                    "present": True,
                    "connected": connected,
                    "battery": pct,
                    "charging": False,
                }
    except Exception:
        pass

    return keyboard, earbuds


def main():
    quick = "--quick" in sys.argv[1:]
    listen_secs = 2.0 if quick else 11.0

    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        f_mouse = pool.submit(probe_mouse, listen_secs)
        f_headset = pool.submit(probe_headset)
        f_bt = pool.submit(probe_bluetooth)

        mouse = f_mouse.result()
        headset = f_headset.result()
        keyboard, earbuds = f_bt.result()

    payload = {
        "timestamp": int(time.time()),
        "mouse": mouse,
        "headset": headset,
        "earbuds": earbuds,
        "keyboard": keyboard,
    }
    print(json.dumps(payload))


if __name__ == "__main__":
    main()
