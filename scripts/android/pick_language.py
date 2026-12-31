#!/usr/bin/env python3
"""Choose the app's language the way a person does: open the app, tap the language control, tap the language.

The app never follows the phone's language (lib/src/languages.dart), so an Arabic phone opens it in English
until someone picks Arabic. Seeding the stored file is not the path a player takes and it did not take
effect, so this walks the real one: the top bar's language control, then the item in the picker.

It fails loudly and early: if the app is still English after the taps, the job stops here instead of
spending the whole run photographing an English app.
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


def dump():
    for _ in range(6):
        adb("shell", "uiautomator", "dump", "/sdcard/window_dump.xml")
        xml = adb("shell", "cat", "/sdcard/window_dump.xml")
        if "<hierarchy" in xml:
            return xml
        time.sleep(2)
    return ""


def nodes(xml):
    out = []
    for tag in re.findall(r"<node[^>]*>", xml):
        out.append(dict(re.findall(r'([\w-]+)="([^"]*)"', tag)))
    return out


def box(node):
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
    if not m:
        return None
    return tuple(int(v) for v in m.groups())


def tap(node):
    b = box(node)
    if not b:
        return False
    adb("shell", "input", "tap", str((b[0] + b[2]) // 2), str((b[1] + b[3]) // 2))
    time.sleep(2)
    return True


def label(node):
    return (node.get("text") or "") + " " + (node.get("content-desc") or "")


def main():
    adb("shell", "am", "force-stop", PKG)
    adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
    time.sleep(10)
    xml = dump()
    ns = nodes(xml)
    print("first screen nodes: %d" % len(ns))

    # the language control in the top bar: named with the language it flips to
    top = [n for n in ns if n.get("clickable") == "true" and box(n) and box(n)[1] < TOPBAR_Y
           and (ARABIC.search(n.get("content-desc") or "") or (n.get("content-desc") or "").strip().lower() in ("english", "language"))]
    print("top bar language candidates: %r" % [(n.get("content-desc"), n.get("bounds")) for n in top])
    if not top:
        print("PICKER_FAILED no language control in the top bar")
        print(xml[:2000])
        return 1
    tap(top[0])
    xml = dump()
    ns = nodes(xml)

    # the picker's items: the language named in its own script, below the bar
    items = [n for n in ns if n.get("clickable") == "true" and box(n) and box(n)[1] >= TOPBAR_Y
             and ARABIC.search(label(n))]
    print("picker candidates: %r" % [(n.get("text"), n.get("content-desc"), n.get("bounds")) for n in items])
    if not items:
        print("PICKER_FAILED the picker did not list Arabic")
        print(" ".join(sorted({l.strip() for n in ns for l in [label(n)] if l.strip()}))[:1500])
        return 1
    tap(items[0])
    time.sleep(4)

    xml = dump()
    ns = nodes(xml)
    strings = [l.strip() for n in ns for l in [label(n)] if l.strip()]
    arabic = [s for s in strings if ARABIC.search(s) and "العربية" not in s]
    print("arabic strings after the tap: %d, first: %r" % (len(arabic), arabic[:6]))
    subprocess.run("mkdir -p results && adb exec-out screencap -p > results/00-language-check.png", shell=True)
    if len(arabic) < 3:
        print("PICKER_FAILED the app is still English after choosing Arabic")
        print(" | ".join(strings[:40])[:1500])
        return 1
    print("PICKER_OK the app reads Arabic; screenshot at results/00-language-check.png")
    adb("shell", "am", "force-stop", PKG)
    return 0


if __name__ == "__main__":
    sys.exit(main())
