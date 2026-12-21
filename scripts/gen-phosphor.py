# Cuts Phosphor glyphs (fill / bold / regular) from the web's @phosphor-icons/react into template SVG imagesets.
# Usage: python3 scripts/gen-phosphor.py ../cordice-web/node_modules/@phosphor-icons/react/dist/defs Cordice/Assets.xcassets/Phosphor
# New glyph: add it to ICONS (solid) or LINEAR (bold stroke) and run again.
import json, os, re, sys
src, out = sys.argv[1], sys.argv[2]
# asset base name -> Phosphor component; linear glyphs use the bold weight for "fill"
ICONS = {
 "chat-circle": "ChatCircle", "chats": "Chats", "phone": "Phone", "users": "Users", "user": "User",
 "user-circle": "UserCircle", "microphone": "Microphone", "camera": "Camera", "video-camera": "VideoCamera",
 "smiley": "Smiley", "sticker": "Sticker", "keyboard": "Keyboard", "squares-four": "SquaresFour",
 "timer": "Timer", "copy-simple": "CopySimple", "copy": "Copy", "key": "Key", "prohibit": "Prohibit",
 "flag": "Flag", "bell": "Bell", "bell-slash": "BellSlash", "images": "Images", "identification-badge": "IdentificationBadge",
 "shield-check": "ShieldCheck", "download-simple": "DownloadSimple", "clock": "Clock", "eye-slash": "EyeSlash",
 "trash": "Trash", "speaker-high": "SpeakerHigh", "magnifying-glass": "MagnifyingGlass", "house": "House",
 "gear-six": "GearSix", "paper-plane-tilt": "PaperPlaneTilt", "paperclip": "Paperclip", "music-notes": "MusicNotes",
 "chart-bar": "ChartBar", "file": "File", "image": "Image", "lock": "Lock", "share-network": "ShareNetwork",
 "push-pin": "PushPin", "info": "Info", "robot": "Robot", "hard-drives": "HardDrives",
}
LINEAR = {"plus": "Plus", "caret-right": "CaretRight", "arrow-up": "ArrowUp", "arrow-bend-up-right": "ArrowBendUpRight",
          "arrow-u-up-left": "ArrowUUpLeft", "at": "At", "check": "Check", "x": "X", "link": "Link"}
def weights(comp):
    t = open(os.path.join(src, comp + ".es.js")).read()
    res = {}
    for m in re.finditer(r'\[\s*"(\w+)",(.*?)\n  \]', t, re.S):
        w, body = m.group(1), m.group(2)
        paths = []
        for p in re.finditer(r'createElement\(\s*"(path|circle|rect|line|polyline)",\s*(\{.*?\})\s*\)', body, re.S):
            attrs = dict(re.findall(r'(\w+):\s*"([^"]*)"', p.group(2)))
            paths.append((p.group(1), attrs))
        res[w] = paths
    return res
CAMEL = {"strokeLinecap": "stroke-linecap", "strokeLinejoin": "stroke-linejoin", "strokeWidth": "stroke-width"}
def svg(paths):
    els = []
    for tag, a in paths:
        if a.get("opacity") == "0.2": continue
        attrs = " ".join(f'{CAMEL.get(k,k)}="{v}"' for k, v in a.items())
        els.append(f"<{tag} {attrs}/>")
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 256 256" fill="#000000">'
            + "".join(els) + "</svg>\n")
os.makedirs(out, exist_ok=True)
json.dump({"info": {"author": "xcode", "version": 1}, "properties": {"provides-namespace": False}}, open(os.path.join(out, "Contents.json"), "w"), indent=2)
def write(name, paths):
    d = os.path.join(out, f"ph.{name}.imageset"); os.makedirs(d, exist_ok=True)
    open(os.path.join(d, f"ph.{name}.svg"), "w").write(svg(paths))
    json.dump({"images": [{"filename": f"ph.{name}.svg", "idiom": "universal"}], "info": {"author": "xcode", "version": 1},
               "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}},
              open(os.path.join(d, "Contents.json"), "w"), indent=2)
for name, comp in ICONS.items():
    w = weights(comp); write(name + ".fill", w["fill"]); write(name, w["regular"])
for name, comp in LINEAR.items():
    w = weights(comp); write(name + ".bold", w["bold"]); write(name, w["regular"])
print(len(os.listdir(out)) - 1, "imagesets")
