#!/usr/bin/env python3
"""Checks for Wuber HUD and its Companion. See RULES.md.

  python3 tools/check.py             run every check
  python3 tools/check.py --accept    accept today's globals as the list (look at what changed first)
  python3 tools/check.py --package   run every check, then build the zips in dist/

Needs Python 3 and a Lua compiler (luac5.1, luac or texluac).
"""
import json, os, re, shutil, subprocess, sys, zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ADDONS = ["WuberHud", "WuberHudCompanion"]
GLOBALS = os.path.join(ROOT, "tools", "globals.json")
PREFIXES = {"WuberHUD", "WUBERHUD", "WUBERHUDGIFT"}          # RULES.md, section 4
SEND_SITES = {"WuberHud": 3, "WuberHudCompanion": 1}          # places that send add-on messages
ACTS = {"SetPrice", "GiftRide", "GiveRide", "SetTemplate"}    # Wuber's own functions we may act through
MAX_LOCALS, MAX_UPVALUES = 198, 55                            # the game stops at 200 and 60
FORBIDDEN = [
    (r"\bRunMacroText\b|\bRunMacro\s*\(", "runs a macro"),
    (r"\bloadstring\s*\(", "runs code from text"),
    (r"\b(CastSpell\w*|UseAction|UseItemByName|UseContainerItem)\s*\(", "casts or uses something"),
    (r"(?<!\")\bAcceptTrade\s*\(", "accepts a trade"),
    (r"\bSendMail\s*\(", "sends mail"),
    (r"\bJoin(Permanent|Temporary)?Channel(ByName)?\s*\(", "joins a channel"),
    (r"\bBNSendGameData\b", "sends over Battle.net"),
    (r"\b(?:W|DR|Wuber)\.[\w.]+\s*=[^=]", "writes into Wuber"),
    (r"\bWuberDB\b", "touches Wuber's saved data"),
    (r"AddOns[\\/]+Wuber[\\/]", "uses a file of Wuber's"),
    (r"SendAddonMessage[^\n]*\"(CHANNEL|GUILD|PARTY|RAID|YELL|SAY|INSTANCE_CHAT|OFFICER)\"", "broadcasts"),
]
LUA53 = {"IDIV", "BAND", "BOR", "BXOR", "SHL", "SHR", "BNOT"}

problems = []


def bad(where, what):
    problems.append("%s: %s" % (where, what))


def strip(src):
    """The code with comments blanked, strings and line numbers kept."""
    out, i, n = [], 0, len(src)
    blank = lambda s: re.sub(r"[^\n]", " ", s)
    while i < n:
        c = src[i]
        if c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            out.append(src[i:j + 1]); i = j + 1
        elif src.startswith("--", i):
            m = re.match(r"--\[(=*)\[", src[i:])
            if m:
                e = src.find("]" + m.group(1) + "]", i)
                e = n if e < 0 else e + len(m.group(1)) + 2
            else:
                e = src.find("\n", i)
                e = n if e < 0 else e
            out.append(blank(src[i:e])); i = e
        else:
            out.append(c); i += 1
    return "".join(out)


def compiler():
    for name in ("luac5.1", "luac", "texluac"):
        if shutil.which(name):
            return name
    sys.exit("No Lua compiler found (luac5.1, luac or texluac).")


def listing(luac, path):
    r = subprocess.run([luac, "-l", "-l", "-o", os.devnull, path], capture_output=True, text=True, errors="replace")
    if r.returncode:
        bad(os.path.relpath(path, ROOT), "syntax: " + (r.stderr.strip() or "does not compile"))
        return None
    return r.stdout


def active_locals(text):
    """[(line, most locals active at once, upvalues)] for each function."""
    out = []
    for block in re.split(r"\n(?=(?:main|function) <)", text):
        head = re.match(r"\s*(?:main|function) <[^:]*:(\d+)", block)
        ups = re.search(r"(\d+) upvalue", block)
        part = re.search(r"locals \(\d+\)[^\n]*\n(.*?)(?:\nupvalues|\Z)", block, re.S)
        if not head or not part:
            continue
        edges = []
        for m in re.finditer(r"^\s*\d+\s+.*?\s(\d+)\s+(\d+)\s*$", part.group(1), re.M):
            edges += [(int(m.group(1)), 1), (int(m.group(2)), -1)]
        now = most = 0
        for _, d in sorted(edges):
            now += d
            most = max(most, now)
        out.append((int(head.group(1)), most, int(ups.group(1)) if ups else 0))
    return out


def used_globals(text):
    """Names read from and written to the global table, with the source line of each."""
    reads, writes, consts = {}, {}, {}
    for l in text.splitlines():
        m = re.match(r"\s*\d+\s+\[(-?\d+)\]\s+(\w+)\s+([-\d ]+?)\s*(?:;\s*(.*))?$", l)
        if not m:
            continue
        line, op, args, note = m.group(1), m.group(2), m.group(3).split(), m.group(4) or ""
        if op == "LOADK":
            consts[args[0]] = note.strip().strip('"')  # (a big function keeps the name in a register first)
        elif op in ("GETTABUP", "SETTABUP") and note.startswith("_ENV"):
            name = re.match(r'_ENV "([^"]+)"', note)
            name = name.group(1) if name else consts.get(args[2] if op == "GETTABUP" else args[1])
            (writes if op == "SETTABUP" else reads).setdefault(name or "?", line)
        elif op in ("GETGLOBAL", "SETGLOBAL"):
            (writes if op == "SETGLOBAL" else reads).setdefault(note.split()[0], line)
    return {"read": reads, "write": writes}


def check(accept):
    luac, found, notes = compiler(), {}, []
    known = json.load(open(GLOBALS)) if os.path.exists(GLOBALS) else {}
    changelog = open(os.path.join(ROOT, "CHANGELOG.md"), encoding="utf-8").read()
    for addon in ADDONS:
        folder = os.path.join(ROOT, addon)
        toc = open(os.path.join(folder, addon + ".toc"), encoding="utf-8").read()
        version = re.search(r"^## Version:\s*(\S+)", toc, re.M)
        version = version.group(1) if version else "?"
        title = {"WuberHud": "Wuber HUD", "WuberHudCompanion": "Wuber HUD Companion"}[addon]
        if not re.search(r"^## %s %s\b" % (re.escape(title), re.escape(version)), changelog, re.M):
            bad("CHANGELOG.md", "nothing about %s %s" % (title, version))
        files = [l.strip().replace("\\", "/") for l in toc.splitlines() if l.strip().endswith(".lua")]
        allg = {"read": {}, "write": {}}
        for name in files:
            path, where = os.path.join(folder, name), addon + "/" + name
            src = open(path, encoding="utf-8", newline="").read()
            code = strip(src)
            line = lambda pos: code.count("\n", 0, pos) + 1
            text = listing(luac, path)
            if text is None:
                continue
            ops = set(re.findall(r"^\s*\d+\s+\[-?\d+\]\s+(\w+)", text, re.M)) & LUA53
            if ops or re.search(r"^\s*goto\s+\w+|//", re.sub(r"\"(?:\\\\.|[^\"\\\\\n])*\"", "", code), re.M):
                bad(where, "uses Lua that the game's 5.1 doesn't have (%s)" % (", ".join(sorted(ops)) or "goto or //"))
            most = (0, 0)
            for at, locs, ups in active_locals(text):
                most = max(most, (locs, at))
                if locs > MAX_LOCALS:
                    bad("%s:%d" % (where, at), "%d locals at once (the game stops at 200)" % locs)
                if ups > MAX_UPVALUES:
                    bad("%s:%d" % (where, at), "%d upvalues (the game stops at 60)" % ups)
            notes.append("%s: %d of 200 locals at the most" % (where, most[0]))
            for k, v in used_globals(text).items():
                for name, at in v.items():
                    allg[k].setdefault(name, "%s:%s" % (where, at))
            for pattern, why in FORBIDDEN:
                for m in re.finditer(pattern, code, re.M):
                    bad("%s:%d" % (where, line(m.start())), why + ": " + m.group(0).strip()[:60])
            for m in re.finditer(r"\b(?:DR|D)\.((?:Set|Gift|Give|Add|Remove|Start|Stop|Skip|Pause|Reset|Clear)\w*)", code):
                if m.group(1) not in ACTS:
                    bad("%s:%d" % (where, line(m.start())), "acts on Wuber through " + m.group(0))
            for m in re.finditer(r"(?<![\w.])L\[(?!\")", code):
                bad("%s:%d" % (where, line(m.start())), 'L[...] with something other than plain text')
            for m in re.finditer(r"(?<![\w.])L\[\"[^\"\n]*\"\]\s*(?:==|~=)|(?:==|~=)\s*L\[", code):
                bad("%s:%d" % (where, line(m.start())), "compares a text that can be translated")
            for m in re.finditer(r"(?<!EditBox)(?::SetText|:AddLine|:AddDoubleLine|\bsay|\bink|\bput_?)\(+(?:[\w.\[\]]+, )?\"([^\"\n]*[A-Za-z]{2}[^\"\n]* [^\"\n]*)\"", code):
                if not m.group(1).startswith("/wuhud "):
                    bad("%s:%d" % (where, line(m.start())), 'text for players without L["..."]: ' + m.group(1)[:50])
            for m in re.finditer(r"\bPREFIX\s*=\s*\"([^\"]+)\"", code):
                if m.group(1) not in PREFIXES:
                    bad("%s:%d" % (where, line(m.start())), "add-on message prefix " + m.group(1))
                if len(m.group(1)) > 16:
                    bad("%s:%d" % (where, line(m.start())), "prefix over 16 characters")
            for m in re.finditer(r"SendAddonMessage\s*,([^\n]*)", code):
                if "PREFIX" not in m.group(1) or '"WHISPER"' not in m.group(1):
                    bad("%s:%d" % (where, line(m.start())), "an add-on message that isn't a whisper on our own prefix")
            sites = len(re.findall(r"(?:pcall\(CI\.SendAddonMessage|SendAddonMessage\s*\()", code))
            if sites != (SEND_SITES[addon] if where.endswith("/" + addon + ".lua") else 0):
                bad(where, "%d places send add-on messages, not the number known: check size and rate, then change SEND_SITES" % sites)
            for m in re.finditer(r"\"[^\"\n]*\bHelper\b[^\"\n]*\"", code):
                bad("%s:%d" % (where, line(m.start())), 'the name "Helper"')
            media = os.path.join(folder, "Media")
            have = {os.path.splitext(f)[0] for f in os.listdir(media)} if os.path.isdir(media) else set()
            for ref in sorted(set(re.findall(r"\"((?:tb|st)_\w+)\"", code)) - have):
                bad(where, "picture or sound missing: " + ref)
        found[addon] = {k: sorted(v) for k, v in allg.items()}
        if not accept:
            for k, word in (("read", "reads"), ("write", "writes")):
                for name in sorted(set(found[addon][k]) - set(known.get(addon, {}).get(k, []))):
                    bad(allg[k][name], "%s a new global: %s" % (word, name))
    if accept:
        json.dump(found, open(GLOBALS, "w"), indent=1)
        print("Accepted: " + ", ".join("%s %d read, %d written" % (a, len(g["read"]), len(g["write"])) for a, g in found.items()))
    tests = os.path.join(ROOT, "tests", "run.lua")
    if os.path.exists(tests):
        lua = next((n for n in ("lua5.1", "lua", "texlua") if shutil.which(n)), None)
        r = subprocess.run([lua, tests], cwd=ROOT, capture_output=True, text=True) if lua else None
        if not r or r.returncode:
            bad("tests", ((r.stdout + r.stderr).strip()[-1500:] if r else "no Lua to run them with"))
    return notes


def package():
    dist = os.path.join(ROOT, "dist")
    os.makedirs(dist, exist_ok=True)
    for addon in ADDONS:
        folder = os.path.join(ROOT, addon)
        version = re.search(r"^## Version:\s*(\S+)", open(os.path.join(folder, addon + ".toc"), encoding="utf-8").read(), re.M).group(1)
        out = os.path.join(dist, "%s-%s.zip" % (addon, version))
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            for base, _, names in os.walk(folder):
                for n in sorted(names):
                    full = os.path.join(base, n)
                    z.write(full, os.path.relpath(full, ROOT))
        print("Built " + os.path.relpath(out, ROOT))


def strings():
    """Every text for players, each once: what a translation needs."""
    texts = {}
    for addon in ADDONS:
        src = strip(open(os.path.join(ROOT, addon, addon + ".lua"), encoding="utf-8").read())
        for m in re.finditer(r'(?<![\w.])L\[("(?:\\.|[^"\\\n])*")\]', src):
            texts.setdefault(m.group(1), None)
    print("\n".join("L[%s] = %s" % (t, t) for t in sorted(texts)))


if __name__ == "__main__":
    if "--strings" in sys.argv:
        strings()
        sys.exit(0)
    for note in check("--accept" in sys.argv):
        print("  " + note)
    if problems:
        print("\n%d problem%s:" % (len(problems), "" if len(problems) == 1 else "s"))
        print("\n".join("  " + p for p in problems))
        sys.exit(1)
    print("All checks passed.")
    if "--package" in sys.argv:
        package()
