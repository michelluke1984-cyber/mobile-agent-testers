#!/usr/bin/env python3
"""Choose the app's language the way a person does: open the app, tap the language control, tap the language.

The app never follows the phone's language (lib/src/languages.dart), so an Arabic phone opens it in English
until someone picks Arabic. Seeding the stored file is not the path a player takes and it did not take
effect, so this walks the real one: the top bar's language control, then the item in the picker.

The first frame is a bare scaffold (18 nodes, no bar), so every step waits for the node it needs instead of
sleeping a fixed time. It fails loudly: if the app is still English after the taps, the job stops here
instead of spending the whole run photographing an English app.
"""
import re
import subprocess
import sys
import time

PKG = sys.argv[1] if len(sys.argv) > 1 else ""
ARABIC = re.compile(r"[\u0600-\u06FF]")
TOPBAR_Y = 400


def adb(*args):
    return subprocess.run(["adb"] + list(args), capture_output=True, text=True).stdout


def shot(path):
    subprocess.run("mkdir -p results && adb exec-out screencap -p > %s" % path, shell=True)


def dump():
    for _ in range(6):
        adb("shell", "uiautomator", "dump", "/sdcard/window_dump.xml")
        xml = adb("shell", "cat", "/sdcard/window_dump.xml")
        if "<hierarchy" in xml:
            return xml
        time.sleep(2)
    return ""


def nodes(xml):
    return [dict(re.findall(r'([\w-]+)="([^"]*)"', tag)) for tag in re.findall(r"<node[^>]*>", xml)]


def box(node):
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
    return tuple(int(v) for v in m.groups()) if m else None


def tap(node):
    b = box(node)
    if not b:
        return False
    adb("shell", "input", "tap", str((b[0] + b[2]) // 2), str((b[1] + b[3]) // 2))
    time.sleep(2)
    return True


def label(node):
    return ((node.get("text") or "") + " " + (node.get("content-desc") or "")).strip()


def top_bar_language(ns):
    """The language control in the top bar: named with the language it flips to."""
    return [n for n in ns if n.get("clickable") == "true" and box(n) and box(n)[1] < TOPBAR_Y
            and (ARABIC.search(n.get("content-desc") or "")
                 or (n.get("content-desc") or "").strip().lower() in ("english", "language"))]


def main():
    adb("shell", "am", "force-stop", PKG)
    adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")

    top, ns = [], []
    for attempt in range(20):
        time.sleep(3)
        xml = dump()
        ns = nodes(xml)
        top = top_bar_language(ns)
        print("attempt %d: %d nodes, %d top bar candidates" % (attempt + 1, len(ns), len(top)))
        if top:
            break
    if not top:
        shot("results/00-language-check.png")
        print("PICKER_FAILED no language control in the top bar")
        print("top bar clickables: %r" % [(n.get("class"), label(n)[:40], n.get("bounds"))
                                          for n in ns if n.get("clickable") == "true" and box(n) and box(n)[1] < TOPBAR_Y])
        print("all labels: %r" % [label(n)[:30] for n in ns if label(n)][:30])
        return 1
    print("language control: %r" % [(n.get("content-desc"), n.get("bounds")) for n in top])
    tap(top[0])

    items = []
    for attempt in range(6):
        xml = dump()
        ns = nodes(xml)
        items = [n for n in ns if n.get("clickable") == "true" and box(n) and box(n)[1] >= TOPBAR_Y
                 and ARABIC.search(label(n))]
        print("picker attempt %d: %d items" % (attempt + 1, len(items)))
        if items:
            break
        time.sleep(2)
    if not items:
        shot("results/00-language-check.png")
        print("PICKER_FAILED the picker did not list Arabic")
        print("labels after the tap: %r" % [label(n)[:30] for n in ns if label(n)][:40])
        return 1
    print("picker items: %r" % [(n.get("text"), n.get("content-desc"), n.get("bounds")) for n in items])
    tap(items[0])
    time.sleep(4)

    xml = dump()
    ns = nodes(xml)
    strings = [label(n) for n in ns if label(n)]
    arabic = [s for s in strings if ARABIC.search(s) and "العربية" not in s]
    print("arabic strings after the tap: %d, first: %r" % (len(arabic), arabic[:6]))
    shot("results/00-language-check.png")
    if len(arabic) < 3:
        print("PICKER_FAILED the app is still English after choosing Arabic")
        print(" | ".join(strings[:40])[:1500])
        return 1
    print("PICKER_OK the app reads Arabic; screenshot at results/00-language-check.png")
    adb("shell", "am", "force-stop", PKG)
    return 0


if __name__ == "__main__":
    sys.exit(main())
