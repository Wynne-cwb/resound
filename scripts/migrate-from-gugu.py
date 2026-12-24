#!/usr/bin/env python3
"""One-shot migration of the meeting data from GuGu back to Resound.

The reverse of GuGu's core/scripts/migrate-resound.ts (2026-11-16).

  --dry-run (default)  read only: what would go where, counts, and what blocks --run
  --run                prepare everything in staging folders next to the targets, then swap by renaming.
                       What was there before is renamed into a dated backup, never deleted.
  --verify             read only: compares GuGu (source) with Resound (target); exit 1 on any mismatch.
                       Run it before opening Resound: the app starts writing to these files.

The GuGu side is only read. Resound's `.env`, `providers.json`, `mcp-sources.json`, `mcp-server.json` and
chats stay where they are and are never opened (only their existence is checked).

Stdlib only; works with the system Python (3.9).
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time

HOME = os.path.expanduser("~")
LIVE_GUGU = os.path.join(HOME, "Library/Application Support/com.wynne.personal-assistant")
LIVE_RESOUND = os.path.join(HOME, "Library/Application Support/Resound")
LIVE_VAULT = os.path.join(HOME, "Documents/Project/Resound/vaults/wayne-resound")
LIVE_MODEL = os.path.join(HOME, "Documents/Project/Resound/experiments/diar-py/models/campplus_zhen.onnx")
DEFAULTS_DOMAIN = "com.wynne.resound"
SPEAKER_MODEL_SHA256 = "aa3cfc16963a10586a9393f5035d6d6b57e98d358b347f80c2a30bf4f00ceba2"

# Any file under the Resound side that still contains this points at GuGu's folder.
NEEDLE = b"com.wynne.personal-assistant"
ARCHIVE = "gugu-archive"
FROM_GUGU = "from-gugu"

# GuGu meetings/ entry -> what happens to it. Anything else is reported as unknown.
LEFT_BEHIND = {
    "engine-config.json": "written by GuGu at each start (paths and settings, no keys)",
    "engine.log": "GuGu's engine log",
    "engine.sock": "socket",
    "migration-report.md": "report of the first migration",
    "self-voice.json": "GuGu's owner voiceprint; Resound names the user like any other speaker",
    "moss": "only the Modal CLI venv and the deploy script; Resound rebuilds them on a deploy",
    ".DS_Store": "Finder file",
}
HANDLED = {
    "vault", "index.sqlite", "live-asr", "models", "failed", "pending",
    "correction-observations.json", "folder-suggestions.json", "llm-usage.jsonl", "summary-templates.json",
}
UNTOUCHED = [".env", "providers.json", "mcp-server.json", "mcp-sources.json", "conversations.json",
             "rec-chats.json", "doc-chats.json"]
# GuGu setting -> Resound UserDefaults key, Resound's own default when the key is missing.
SETTINGS = [
    ("autoDetect", "resound.toggle.autodetect", True),
    ("autoStart", "resound.toggle.autostart", False),
    ("autoStop", "resound.toggle.autostop", False),
    ("recBadge", "resound.toggle.recbadge", True),
    ("calendarLink", "resound.toggle.calendarlink", True),
    ("liveTranscript", "resound.toggle.liveTranscript", False),
    ("liveTranslate", "resound.toggle.liveTranslate", False),
]


class MigrationError(Exception):
    pass


def out(line=""):
    print(line, flush=True)


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return "%d B" % n if unit == "B" else "%.1f %s" % (n, unit)
        n /= 1024.0


# ── paths ────────────────────────────────────────────────────────────────────────────────────


def clean_path(name, value):
    """Absolute, normalized path without control characters or `..` segments."""
    if not value or len(value) > 1024 or re.search(r"[\x00-\x1f]", value) or not os.path.isabs(value):
        raise MigrationError("%s must be an absolute path" % name)
    if ".." in value.split("/"):
        raise MigrationError("%s must not contain .." % name)
    p = os.path.normpath(value)
    if p == "/":
        raise MigrationError("%s is not a usable path" % name)
    return p


def same_path(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


def overlaps(a, b):
    a, b = os.path.realpath(a), os.path.realpath(b)
    return a == b or a.startswith(b + os.sep) or b.startswith(a + os.sep)


class Ctx:
    def __init__(self, args):
        self.gugu = clean_path("--gugu-data", args.gugu_data)
        self.support = clean_path("--resound-support", args.resound_support)
        self.vault = clean_path("--vault", args.vault)
        self.model = clean_path("--speaker-model", args.speaker_model)
        self.domain = args.defaults_domain
        if not re.match(r"^(/[^\x00-\x1f]+\.plist|[A-Za-z0-9._-]{1,200})$", self.domain):
            raise MigrationError("--defaults-domain must be a domain name or an absolute .plist path")
        self.templates = args.templates
        self.apply_settings = args.apply_settings
        self.src = os.path.join(self.gugu, "meetings")
        self.src_vault = os.path.join(self.src, "vault")
        self.src_index = os.path.join(self.src, "index.sqlite")
        self.dst_index = os.path.join(self.support, "index.sqlite")
        self.live_gugu = same_path(self.gugu, LIVE_GUGU)
        self.live_resound = same_path(self.support, LIVE_RESOUND) or same_path(self.vault, LIVE_VAULT)


# ── files ────────────────────────────────────────────────────────────────────────────────────


def visible(d):
    return sorted(n for n in os.listdir(d) if not n.startswith(".")) if os.path.isdir(d) else []


def walk_files(root):
    """Relative path of every file and symlink under root (a file root yields '')."""
    if not os.path.isdir(root) or os.path.islink(root):
        yield ""
        return
    for d, dirs, files in os.walk(root):
        dirs.sort()
        for n in list(dirs):
            if os.path.islink(os.path.join(d, n)):
                files.append(n)
        for n in sorted(files):
            yield os.path.relpath(os.path.join(d, n), root)


def left_out(rel):
    """Vault entries that stay in GuGu only: recently deleted recordings and the cached embeddings of the
    owner's voiceprint (gitignored). The per-recording self.json is tracked by git, so it stays: without
    it Resound's next auto push would delete those files from the shared remote. Resound ignores it."""
    parts = rel.split(os.sep)
    return parts[0] == ".trash" or parts[-2:] == ["cache", "self-audio.plist"]


def digest(path):
    """(kind, sha256, contains NEEDLE) of a file, (kind, link target, ...) of a symlink."""
    if os.path.islink(path):
        t = os.readlink(path)
        return ("link", t, NEEDLE.decode() in t)
    h = hashlib.sha256()
    found, tail = False, b""
    with open(path, "rb") as f:
        while True:
            b = f.read(4 << 20)
            if not b:
                break
            h.update(b)
            if not found:
                found = NEEDLE in tail + b
                tail = b[-len(NEEDLE):]
    return ("file", h.hexdigest(), found)


def tree_digest(root):
    return {rel: digest(os.path.join(root, rel) if rel else root) for rel in walk_files(root)}


def tree_stamp(root):
    """Cheap fingerprint of a tree (sizes and mtimes) to prove the source was not modified."""
    h = hashlib.sha256()
    for rel in walk_files(root):
        st = os.lstat(os.path.join(root, rel))
        h.update(("%s\0%d\0%d\n" % (rel, st.st_size, st.st_mtime_ns)).encode("utf-8", "surrogateescape"))
    return h.hexdigest()


def clone(src, dst):
    """APFS clone (cp -c falls back to a plain copy on its own); -p keeps modes and times."""
    if os.path.lexists(dst):
        raise MigrationError("refusing to overwrite %s" % dst)
    r = subprocess.run(["/bin/cp", "-cpR", src, dst], stderr=subprocess.PIPE)
    if r.returncode != 0:
        raise MigrationError("cp failed for %s: %s" % (src, r.stderr.decode(errors="replace")[:300]))


def clone_vault(src, dst):
    """Clones the vault into a new folder without the entries of left_out()."""
    os.mkdir(dst)
    for n in sorted(os.listdir(src)):
        if not left_out(n):
            clone(os.path.join(src, n), os.path.join(dst, n))
    for rel in list(walk_files(dst)):
        if left_out(rel):
            os.remove(os.path.join(dst, rel))
            if not os.listdir(os.path.dirname(os.path.join(dst, rel))):
                os.rmdir(os.path.dirname(os.path.join(dst, rel)))
    shutil.copystat(src, dst)


def trashed(vault):
    return sorted(n for n in visible(os.path.join(vault, ".trash")) if os.path.exists(os.path.join(vault, ".trash", n, "recording.yaml")))


def folders(vault):
    """(folder id, name, parent id) and recording -> folder, from library.json."""
    lib = read_json(os.path.join(vault, "library.json"), {})
    return [(f["id"], f["name"], f.get("parentId")) for f in lib.get("folders", [])], lib.get("assign", {})


ANONYMOUS = re.compile(r"^(\?|unknown|说话人\s*\d+|S\d+|speaker[ _]?\d+)$", re.I)


def speaker_labels(vault):
    """{recording folder: {speaker name: [(start, end), ...]}} from every diarization.json."""
    res = {}
    root = os.path.join(vault, "recordings")
    for d, _, files in os.walk(root):
        if "diarization.json" in files:
            m = res.setdefault(os.path.relpath(d, root), {})
            for seg in read_json(os.path.join(d, "diarization.json")):
                m.setdefault(seg["speaker"], []).append((seg["start"], seg["end"]))
    return res


def named(labels):
    return {n for m in labels.values() for n in m if not ANONYMOUS.match(n)}


def index_speakers(path):
    """Enrolled voices {name: (count, vector)} and {(recording, speaker): chunks}."""
    db = open_ro(path)
    try:
        return ({n: (c, v) for n, c, v in db.execute("select name, count, vec from speaker_refs")},
                {(a, b): c for a, b, c in db.execute("select recording_id, person_id, count(*) from chunks where person_id is not null group by 1, 2")})
    finally:
        db.close()


def write_text(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)


def read_json(path, default=None):
    if not os.path.exists(path):
        return default
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def dump(obj):
    return json.dumps(obj, ensure_ascii=False, indent=2) + "\n"


def git(d, *args):
    r = subprocess.run(["git", "--no-optional-locks", "-C", d] + list(args), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.stdout.decode(errors="replace").strip() if r.returncode == 0 else None


def manifest_ids(vault, kind="recordings", name="recording.yaml"):
    """ids in <vault>/<kind>/**/<name>; the same folders Resound's findRecordings walks."""
    ids = []
    for d, _, files in os.walk(os.path.join(vault, kind)):
        if name in files:
            with open(os.path.join(d, name), encoding="utf-8") as f:
                for line in f:
                    if line.startswith("id:"):
                        ids.append(line[3:].strip().strip('"'))
                        break
    return sorted(ids)


# ── sqlite ───────────────────────────────────────────────────────────────────────────────────


def quote(name):
    return '"' + name.replace('"', '""') + '"'


def open_ro(path):
    # as_uri-style escaping: '?', '#' and '%' would end or change the path.
    p = path.replace("%", "%25").replace("?", "%3f").replace("#", "%23")
    return sqlite3.connect("file:%s?mode=ro" % p, uri=True)


def plain_tables(db):
    """Ordinary tables, the shadow tables of chunks_fts / chunks_vec included (vec0 is not loaded here)."""
    rows = db.execute("select name, sql from sqlite_master where type = 'table' order by name").fetchall()
    return [n for n, s in rows if not (s or "").upper().startswith("CREATE VIRTUAL TABLE")]


def index_counts(path):
    db = open_ro(path)
    try:
        return {t: db.execute("select count(*) from %s" % quote(t)).fetchone()[0] for t in plain_tables(db)}
    finally:
        db.close()


def index_digests(path):
    db = open_ro(path)
    try:
        res = {}
        for t in plain_tables(db):
            h, n = hashlib.sha256(), 0
            for row in db.execute("select * from %s" % quote(t)):
                n += 1
                for v in row:
                    b = v if isinstance(v, bytes) else repr(v).encode("utf-8", "surrogatepass")
                    h.update(b"%d:" % len(b))
                    h.update(b)
            res[t] = (n, h.hexdigest())
        return res
    finally:
        db.close()


def index_ids(path):
    db = open_ro(path)
    try:
        return sorted(r[0] for r in db.execute("select id from recordings"))
    finally:
        db.close()


def index_integrity(path):
    db = open_ro(path)
    try:
        bad = []
        for t in plain_tables(db):
            r = "; ".join(str(x[0]) for x in db.execute("pragma integrity_check(%s)" % quote(t)))
            if r != "ok":
                bad.append("%s: %s" % (t, r))
        return " | ".join(bad) or "ok"
    finally:
        db.close()


def backup_index(src, dst):
    a, b = open_ro(src), sqlite3.connect(dst)
    try:
        a.backup(b)
    finally:
        b.close()
        a.close()
    os.chmod(dst, 0o600)


def read_pa(ctx):
    """Meeting settings, voice links and the engine state from pa.sqlite. Opening a WAL database can
    create files next to it, so a private temporary clone is read and removed, never the original."""
    info = {"settings": {}, "voice_links": [], "voice_external": [], "state": None, "new_chats": 0}
    src = os.path.join(ctx.gugu, "pa.sqlite")
    if not os.path.exists(src):
        return info
    with tempfile.TemporaryDirectory(prefix="resound-migrate-") as tmp:
        for suffix in ("", "-wal"):
            if os.path.exists(src + suffix):
                clone(src + suffix, os.path.join(tmp, "pa.sqlite" + suffix))
        db = sqlite3.connect(os.path.join(tmp, "pa.sqlite"))
        try:
            have = {r[0] for r in db.execute("select name from sqlite_master where type = 'table'")}
            if "settings" in have:
                row = db.execute("select value from settings where key = 'meetings'").fetchone()
                s = json.loads(row[0]) if row else {}
                info["settings"] = s if isinstance(s, dict) else {}
            if "voice_links" in have:
                info["voice_links"] = [{"voice": v, "slack_id": s, "linked_at": t} for v, s, t in
                                       db.execute("select voice, slack_id, linked_at from voice_links order by voice")]
            if "voice_external" in have:
                info["voice_external"] = [{"voice": v, "marked_at": t} for v, t in
                                          db.execute("select voice, marked_at from voice_external order by voice")]
            if "meeting_engine_state" in have:
                info["state"] = db.execute("select recording, ingesting, working, pid from meeting_engine_state").fetchone()
            if "meeting_chats" in have:
                info["new_chats"] = db.execute("select count(*) from meeting_chats where source <> 'resound'").fetchone()[0]
        finally:
            db.close()
    return info


# ── merged and converted files ───────────────────────────────────────────────────────────────


def owner_names(ctx):
    """What GuGu fills into {me} and {me_about}."""
    owner = (read_json(os.path.join(ctx.src, "engine-config.json"), {}) or {}).get("owner") or {}
    name, about = str(owner.get("name") or "").strip(), str(owner.get("about") or "").strip()
    return name, "%s（%s）" % (name, about) if name and about else name


def converted_templates(ctx):
    """GuGu's templates with {me} / {me_about} filled in: Resound does not know these placeholders."""
    me, about = owner_names(ctx)
    res = read_json(os.path.join(ctx.src, "summary-templates.json"), [])
    for t in res:
        p = t.get("prompt", "")
        if "{me" in p:
            if not me:
                raise MigrationError("a template uses {me} but engine-config.json has no owner name")
            t["prompt"] = p.replace("{me_about}", about).replace("{me}", me)
    return res


def merged_corrections(ctx, resound_file):
    a = read_json(os.path.join(ctx.src, "correction-observations.json"), [])
    seen = {(o.get("from"), o.get("to")) for o in a}
    return a + [o for o in read_json(resound_file, []) if (o.get("from"), o.get("to")) not in seen]


def merged_suggestions(ctx, resound_file):
    res = dict(read_json(resound_file, {}))
    res.update(read_json(os.path.join(ctx.src, "folder-suggestions.json"), {}))
    return res


def usage_lines(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return [l.rstrip("\n") for l in f if l.strip()]


def merged_usage(ctx, resound_file):
    lines = usage_lines(os.path.join(ctx.src, "llm-usage.jsonl"))
    seen = set(lines)
    lines += [l for l in usage_lines(resound_file) if l not in seen]

    def ts(line):
        try:
            return str(json.loads(line).get("ts", ""))
        except (ValueError, AttributeError):
            return ""
    return sorted(lines, key=ts)


def failed_items(ctx):
    """GuGu's failed and dismissed recordings Resound does not already hold: (name, source path)."""
    base, have, items = os.path.join(ctx.src, "failed"), os.path.join(ctx.support, "failed-recordings"), []
    for d in (base, os.path.join(base, "dismissed")):
        for n in visible(d):
            p = os.path.join(d, n)
            if p == os.path.join(base, "dismissed"):
                continue
            twin = os.path.join(have, n)
            if os.path.isfile(p) and os.path.isfile(twin) and os.path.getsize(p) == os.path.getsize(twin) \
                    and digest(p)[1] == digest(twin)[1]:
                continue
            items.append((n, p))
    return items


def path_map(ctx):
    """GuGu locations -> Resound locations, for the scripts of the live-asr venv. A venv written by the
    live GuGu names the live folder even when the source is a copy, so both spellings are mapped."""
    pairs = []
    for base in {ctx.src, os.path.join(LIVE_GUGU, "meetings")}:
        for sub in ("live-asr", "models"):
            pairs.append((os.path.join(base, sub).encode(), os.path.join(ctx.support, sub).encode()))
    return sorted(pairs, key=lambda p: -len(p[0]))


def relocated(data, pairs):
    for a, b in pairs:
        data = data.replace(a, b)
    return data


def relocate_runtime(root, pairs):
    """Rewrites GuGu paths in the venv's text files and drops bytecode caches (they embed the old path
    and Python writes them again). Returns (files rewritten, caches dropped)."""
    changed = dropped = 0
    for d, dirs, files in os.walk(root):
        if "__pycache__" in dirs:
            shutil.rmtree(os.path.join(d, "__pycache__"))
            dirs.remove("__pycache__")
            dropped += 1
        for n in files:
            p = os.path.join(d, n)
            if os.path.islink(p):
                continue
            with open(p, "rb") as f:
                data = f.read()
            if NEEDLE not in data or b"\0" in data:
                continue
            st = os.stat(p)
            with open(p, "wb") as f:
                f.write(relocated(data, pairs))
            os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns))
            changed += 1
    return changed, dropped


# ── settings (UserDefaults) ──────────────────────────────────────────────────────────────────


def read_default(domain, key):
    r = subprocess.run(["defaults", "read", domain, key], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.stdout.decode(errors="replace").strip() if r.returncode == 0 else None


def setting_diffs(ctx, settings):
    diffs = []
    for name, key, default in SETTINGS:
        if not isinstance(settings.get(name), bool):
            continue
        raw = read_default(ctx.domain, key)
        now = default if raw is None else raw.lower() in ("1", "true", "yes")
        if now != settings[name]:
            diffs.append((key, now, settings[name]))
    return diffs


# ── checks before a run ──────────────────────────────────────────────────────────────────────


def processes():
    r = subprocess.run(["ps", "-axo", "pid=,args="], stdout=subprocess.PIPE)
    res = []
    for line in r.stdout.decode(errors="replace").splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0].isdigit() and int(parts[0]) != os.getpid():
            res.append((int(parts[0]), parts[1]))
    return res


def holders(path):
    if not os.path.exists(path):
        return []
    r = subprocess.run(["lsof", "-t", "--", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return [int(x) for x in r.stdout.split() if x.isdigit() and int(x) != os.getpid()]


class Plan:
    def __init__(self):
        self.blockers, self.warnings, self.lines = [], [], []


def make_plan(ctx):
    p = Plan()
    block, warn, say = p.blockers.append, p.warnings.append, p.lines.append

    for a in (ctx.support, ctx.vault):
        if overlaps(ctx.gugu, a):
            block("GuGu's data and a Resound folder overlap: %s" % a)
    if overlaps(ctx.support, ctx.vault):
        block("the vault and Resound's support folder overlap")

    procs = processes()
    if ctx.live_gugu:
        # argv[0] only: other processes may mention these paths in their arguments. The `mcp serve`
        # children of Claude/Codex are fine: they only read, through the engine or the index.
        n = [pid for pid, a in procs if re.match(r"\S*/GuGu\.app/Contents/MacOS/(personal-assistant|resound-engine serve|node\s.*/core/core\.mjs)", a)]
        if n:
            block("GuGu is running (pid %s): quit it first" % ", ".join(map(str, n)))
    if ctx.live_resound:
        n = [pid for pid, a in procs if re.match(r"\S*/Resound[^/\s]*\.app/Contents/MacOS/Resound(\s|$)", a)
             or (re.match(r"\S*/(resound-cli|resound)\s", a) and " mcp serve" not in a)]
        if n:
            block("Resound is running (pid %s): quit it first" % ", ".join(map(str, n)))
        left = [n for n in os.listdir(tempfile.gettempdir()) if n.startswith(("resound-mic-", "resound-sys-"))]
        if left:
            warn("%d capture file(s) of an unfinished Resound recording in %s" % (len(left), tempfile.gettempdir()))
    for f in (ctx.src_index, ctx.dst_index):
        h = holders(f)
        if h:
            block("%s is open in pid %s" % (f, ", ".join(map(str, h))))
        for suffix in ("-journal", "-wal"):
            if os.path.exists(f + suffix) and os.path.getsize(f + suffix) > 0:
                block("%s%s exists: the database was not closed cleanly" % (f, suffix))

    for need in (ctx.src_vault, ctx.vault):
        if not os.path.exists(os.path.join(need, "resound.yaml")):
            block("not a Resound vault (no resound.yaml): %s" % need)
    for need in (ctx.src_index, ctx.dst_index):
        if not os.path.exists(need):
            block("index not found: %s" % need)
    if p.blockers and not (os.path.isdir(ctx.src_vault) and os.path.isdir(ctx.vault)
                           and os.path.exists(ctx.src_index) and os.path.exists(ctx.dst_index)):
        return p, None

    for d in (os.path.join(ctx.src, "pending"), os.path.join(ctx.support, "pending-recordings")):
        if visible(d):
            block("%d recording(s) not finished in %s" % (len(visible(d)), d))
    pa = read_pa(ctx)
    if pa["state"] and (pa["state"][0] or pa["state"][1]):
        alive = pa["state"][3] in [pid for pid, _ in procs]
        (block if alive else warn)("GuGu's last state says recording=%s, transcribing=%s" % pa["state"][:2])
    if os.path.lexists(os.path.join(ctx.support, ARCHIVE)):
        block("%s exists: this migration already ran" % os.path.join(ctx.support, ARCHIVE))

    src_ids, dst_ids = manifest_ids(ctx.src_vault), manifest_ids(ctx.vault)
    only = sorted(set(dst_ids) - set(src_ids))
    if only:
        block("%d recording(s) exist only in Resound and would disappear: %s" % (len(only), ", ".join(only[:5])))
    only = set(manifest_ids(ctx.vault, "documents", "document.yaml")) - set(manifest_ids(ctx.src_vault, "documents", "document.yaml"))
    if only:
        block("%d document(s) exist only in Resound" % len(only))
    if src_ids != index_ids(ctx.src_index):
        warn("GuGu's index and vault do not list the same recordings")
    for v in (ctx.src_vault, ctx.vault):
        st = git(v, "status", "--porcelain")
        if st is None:
            warn("git status failed in %s" % v)
        elif st:
            warn("uncommitted changes (%d) in %s" % (len(st.splitlines()), v))

    if not os.path.exists(ctx.model):
        block("speaker model not found: %s (SPEAKER_MODEL in Resound's .env points at it)" % ctx.model)
    elif digest(ctx.model)[1] != SPEAKER_MODEL_SHA256:
        block("speaker model differs from the one that made the voiceprints: %s" % ctx.model)
    for n in (".env", "providers.json"):
        if ctx.live_resound and not os.path.exists(os.path.join(ctx.support, n)):
            warn("%s is missing from Resound's folder: set it up in the app" % n)
    unknown = [n for n in os.listdir(ctx.src) if n not in HANDLED and n not in LEFT_BEHIND
               and not n.startswith("summary-templates.backup-")]
    if unknown:
        warn("not migrated, unknown entries in GuGu's folder: %s" % ", ".join(sorted(unknown)))
    if pa["new_chats"]:
        warn("%d chat(s) created in GuGu have no home in Resound" % pa["new_chats"])

    a, b = index_counts(ctx.src_index), index_counts(ctx.dst_index)
    say("source: %s" % ctx.src)
    say("target: %s" % ctx.support)
    say("target vault: %s" % ctx.vault)
    say("")
    say("replaced (the current one becomes a dated backup):")
    say("  vault: %d recordings (Resound now %d), git %s -> %s" % (
        len(src_ids), len(dst_ids), (git(ctx.vault, "rev-parse", "HEAD") or "-")[:7], (git(ctx.src_vault, "rev-parse", "HEAD") or "-")[:7]))
    say("  index.sqlite: %s" % ", ".join("%s %d (now %d)" % (t, a.get(t, 0), b.get(t, 0)) for t in (
        "recordings", "chunks", "chunks_vec_rowids", "speaker_refs", "embedding_cache", "enrichment_cache", "documents", "doc_links")))
    fs, _ = folders(ctx.src_vault)
    say("  folders: %d, %d of them nested (kept as they are; needs a Resound that knows parentId)" % (len(fs), sum(1 for f in fs if f[2])))
    say("  speakers: %d names in recordings, %d enrolled voices" % (len(named(speaker_labels(ctx.src_vault))), len(index_speakers(ctx.src_index)[0])))
    t = trashed(ctx.src_vault)
    say("  recently deleted, left in GuGu only: %d%s" % (len(t), " (%s)" % ", ".join(t) if t else ""))
    say("merged:")
    say("  correction-observations.json: %d" % len(merged_corrections(ctx, os.path.join(ctx.support, "correction-observations.json"))))
    say("  folder-suggestions.json: %d" % len(merged_suggestions(ctx, os.path.join(ctx.support, "folder-suggestions.json"))))
    say("  llm-usage.jsonl: %d lines" % len(merged_usage(ctx, os.path.join(ctx.support, "llm-usage.jsonl"))))
    say("templates (--templates %s): %s" % (ctx.templates, "Resound's current file stays; GuGu's go to %s" % ARCHIVE
        if ctx.templates == "resound" else "GuGu's %d, {me} filled in" % len(converted_templates(ctx))))
    say("added:")
    for n in ("live-asr", "models/hf"):
        say("  %s: %s" % (n, "yes" if os.path.isdir(os.path.join(ctx.src, n)) else "none in GuGu"))
    say("  failed-recordings/%s: %d item(s)" % (FROM_GUGU, len(failed_items(ctx))))
    say("  %s: voice-links.json (%d), settings, templates" % (ARCHIVE, len(pa["voice_links"])))
    say("not touched: %s" % ", ".join(UNTOUCHED))
    say("not migrated: %s" % ", ".join(sorted(n for n in LEFT_BEHIND if n != ".DS_Store" and os.path.lexists(os.path.join(ctx.src, n)))))
    diffs = setting_diffs(ctx, pa["settings"])
    say("settings that differ (%s): %s" % ("will be written" if ctx.apply_settings else "only reported; --apply-settings writes them",
        "; ".join("%s %s -> %s" % d for d in diffs) or "none"))
    return p, pa


# ── run ──────────────────────────────────────────────────────────────────────────────────────


def archive_files(ctx, pa):
    """What Resound has no home for, kept as plain files (no GuGu paths, no keys)."""
    settings = {k: v for k, v in pa["settings"].items() if k != "vaultPath"}
    return {"voice-links.json": dump({"links": pa["voice_links"], "external": pa["voice_external"]}),
            "meeting-settings.json": dump(settings),
            "summary-templates.json": dump(converted_templates(ctx))}


def run(ctx):
    t0 = time.time()
    plan, pa = make_plan(ctx)
    if plan.blockers:
        out("cannot run:")
        for b in plan.blockers:
            out("  x " + b)
        return 2
    for w in plan.warnings:
        out("  ! " + w)

    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    stage = os.path.join(ctx.support, ".incoming-" + stamp)
    stage_vault = os.path.join(os.path.dirname(ctx.vault), ".%s.incoming-%s" % (os.path.basename(ctx.vault), stamp))
    backup = os.path.join(ctx.support, "backups", "before-gugu-" + stamp)
    backup_vault = ctx.vault + ".before-gugu-" + stamp
    before = tree_stamp(ctx.src)
    failed = failed_items(ctx)

    def step(label):
        out("[%5.1fs] %s" % (time.time() - t0, label))

    # 1. Prepare everything aside; a failure here leaves the Resound data as it was.
    out("staging folders (left in place if a step fails): %s, %s" % (stage, stage_vault))
    os.mkdir(stage, 0o700)
    step("clone the vault")
    clone_vault(ctx.src_vault, stage_vault)
    step("back up the index (SQLite online backup)")
    backup_index(ctx.src_index, os.path.join(stage, "index.sqlite"))
    items = ["index.sqlite"]
    step("merge and convert the small files")
    for name, merge, render in (
            ("correction-observations.json", merged_corrections, dump),
            ("folder-suggestions.json", merged_suggestions, dump),
            ("llm-usage.jsonl", merged_usage, lambda ls: "".join(l + "\n" for l in ls))):
        write_text(os.path.join(stage, name), render(merge(ctx, os.path.join(ctx.support, name))))
        items.append(name)
    if ctx.templates == "gugu":
        write_text(os.path.join(stage, "summary-templates.json"), dump(converted_templates(ctx)))
        items.append("summary-templates.json")
    os.mkdir(os.path.join(stage, ARCHIVE), 0o700)
    for n, text in archive_files(ctx, pa).items():
        write_text(os.path.join(stage, ARCHIVE, n), text)
    items.append(ARCHIVE)
    if os.path.isdir(os.path.join(ctx.src, "live-asr")):
        step("clone the live transcript runtime")
        clone(os.path.join(ctx.src, "live-asr"), os.path.join(stage, "live-asr"))
        step("  %d file(s) rewritten, %d bytecode cache(s) dropped" % relocate_runtime(os.path.join(stage, "live-asr"), path_map(ctx)))
        items.append("live-asr")
    if os.path.isdir(os.path.join(ctx.src, "models/hf")):
        step("clone the live transcript models")
        os.mkdir(os.path.join(stage, "models"))
        clone(os.path.join(ctx.src, "models/hf"), os.path.join(stage, "models/hf"))
        items.append("models")
    if failed:
        # The existing folder is cloned so the swap stays one rename per item.
        step("clone failed recordings")
        dst = os.path.join(stage, "failed-recordings")
        if os.path.isdir(os.path.join(ctx.support, "failed-recordings")):
            clone(os.path.join(ctx.support, "failed-recordings"), dst)
        else:
            os.mkdir(dst)
        os.mkdir(os.path.join(dst, FROM_GUGU))
        for n, src in failed:
            clone(src, os.path.join(dst, FROM_GUGU, n))
        items.append("failed-recordings")
    if manifest_ids(stage_vault) != manifest_ids(ctx.src_vault) \
            or index_counts(os.path.join(stage, "index.sqlite")) != index_counts(ctx.src_index):
        raise MigrationError("the prepared copy does not match GuGu; nothing was swapped. Prepared files: %s, %s" % (stage, stage_vault))
    if tree_stamp(ctx.src) != before:
        raise MigrationError("GuGu's data changed while copying; nothing was swapped. Prepared files: %s, %s" % (stage, stage_vault))

    # 2. Swap by renaming; undone in reverse order when a rename fails.
    step("swap (renames only)")
    os.makedirs(backup, mode=0o700)
    done = []

    def move(a, b):
        if os.path.lexists(b):
            raise MigrationError("refusing to overwrite %s" % b)
        os.rename(a, b)
        done.append((a, b))
    try:
        move(ctx.vault, backup_vault)
        move(stage_vault, ctx.vault)
        for n in items:
            if os.path.lexists(os.path.join(ctx.support, n)):
                move(os.path.join(ctx.support, n), os.path.join(backup, n))
            move(os.path.join(stage, n), os.path.join(ctx.support, n))
        write_text(os.path.join(backup, "swap.json"), dump({"vault_backup": backup_vault, "items": items}))
    except BaseException:
        for a, b in reversed(done):
            os.rename(b, a)
        out("x swap failed: everything was renamed back")
        raise
    os.rmdir(stage)

    if ctx.apply_settings:
        step("write settings")
        r = subprocess.run(["defaults", "export", ctx.domain, os.path.join(backup, "defaults.plist")], stdout=subprocess.DEVNULL)
        if r.returncode != 0:
            raise MigrationError("data is migrated, but the settings could not be backed up and were not written")
        for key, _, value in setting_diffs(ctx, pa["settings"]):
            subprocess.run(["defaults", "write", ctx.domain, key, "-bool", "true" if value else "false"], check=True)
    step("done. Next: --verify, before opening Resound")
    out("backup: %s" % backup)
    out("backup of the vault: %s" % backup_vault)
    return 0


# ── verify ───────────────────────────────────────────────────────────────────────────────────


def compare_trees(a, b):
    """Differences between two {rel: digest} maps, and the files of b that still name GuGu's folder."""
    missing, extra = sorted(set(a) - set(b)), sorted(set(b) - set(a))
    differ = sorted(r for r in a if r in b and a[r][:2] != b[r][:2])
    parts = ["%s %d: %s" % (label, len(xs), ", ".join(xs[:3])) for label, xs in
             (("missing", missing), ("extra", extra), ("different", differ)) if xs]
    return "; ".join(parts), [r for r in b if b[r][2]]


def verify(ctx):
    results = []

    def check(name, ok, detail="", warn=False):
        results.append(ok or warn)
        out("%s %s%s" % ("ok  " if ok else ("warn" if warn else "FAIL"), name, ": " + detail if detail else ""))

    archive = os.path.join(ctx.support, ARCHIVE)
    if not os.path.isdir(archive):
        check("migration ran", False, "%s does not exist" % archive)
        return 1
    leftovers = []

    src_ids, ids = manifest_ids(ctx.src_vault), manifest_ids(ctx.vault)
    check("recording ids, vault", src_ids == ids and len(set(ids)) == len(ids), "GuGu %d, Resound %d" % (len(src_ids), len(ids)))
    check("recording ids, index", index_ids(ctx.dst_index) == ids, "index %d" % len(index_ids(ctx.dst_index)))
    a, b = {k: v for k, v in tree_digest(ctx.src_vault).items() if not left_out(k)}, tree_digest(ctx.vault)
    diff, left = compare_trees(a, b)
    leftovers += ["vault/" + r for r in left]
    check("vault files, sha256 each (.git included)", not diff, diff or "%d files" % len(b))
    t = trashed(ctx.src_vault)
    check("recently deleted stay in GuGu only", not os.path.lexists(os.path.join(ctx.vault, ".trash")) and not set(t) & set(ids), "%d" % len(t))
    f1, f2 = folders(ctx.src_vault), folders(ctx.vault)
    check("folders, nesting and recordings in them", f1 == f2, "%d folders, %d nested, %d recordings filed" % (len(f2[0]), sum(1 for f in f2[0] if f[2]), len(f2[1])))
    l1, l2 = speaker_labels(ctx.src_vault), speaker_labels(ctx.vault)
    bad = sorted(k for k in set(l1) | set(l2) if l1.get(k) != l2.get(k))
    check("speaker names, recording by recording", not bad, "different: " + ", ".join(bad[:3]) if bad else
          "%d recordings, %d names, %d name-in-recording pairs" % (len(l2), len(named(l2)), sum(len([n for n in m if not ANONYMOUS.match(n)]) for m in l2.values())))
    (r1, c1), (r2, c2) = index_speakers(ctx.src_index), index_speakers(ctx.dst_index)
    check("enrolled voices (name, count, voiceprint)", r1 == r2, "%d" % len(r2))
    check("speaker names in the search index", c1 == c2, "%d recording/name pairs" % len(c2))
    lost = {x["voice"] for x in read_pa(ctx)["voice_links"]} - set(r2)
    check("voices picked from Slack are enrolled under their name", not lost, "missing %d" % len(lost) if lost else "")
    h1, h2 = git(ctx.src_vault, "rev-parse", "HEAD"), git(ctx.vault, "rev-parse", "HEAD")
    check("vault git HEAD", bool(h1) and h1 == h2, (h2 or "-")[:12])
    check("vault git remote", git(ctx.src_vault, "remote", "get-url", "origin") == git(ctx.vault, "remote", "get-url", "origin"))
    st, st_src = git(ctx.vault, "status", "--porcelain"), git(ctx.src_vault, "status", "--porcelain")
    check("vault git status", st is not None and st == st_src, "clean" if st == "" else "%s change(s)" % (len(st.splitlines()) if st else "?"))

    a, b = index_digests(ctx.src_index), index_digests(ctx.dst_index)
    bad = sorted(t for t in set(a) | set(b) if a.get(t) != b.get(t))
    check("index rows and content, every table", not bad, "different: " + ", ".join(bad) if bad else
          "%d tables; %s" % (len(b), ", ".join("%s %d" % (t, b[t][0]) for t in ("recordings", "chunks", "chunks_vec_rowids", "speaker_refs", "embedding_cache") if t in b)))
    ic = index_integrity(ctx.dst_index)
    check("index integrity_check", ic == "ok", ic)
    if digest(ctx.dst_index)[2]:
        leftovers.append("index.sqlite")

    swaps = [os.path.join(ctx.support, "backups", n, "swap.json") for n in visible(os.path.join(ctx.support, "backups")) if n.startswith("before-gugu-")]
    swap = read_json(swaps[-1]) if swaps else None
    old = os.path.dirname(swaps[-1]) if swaps else ctx.support

    def at(n):
        return os.path.join(ctx.support, n)
    # Merged again from GuGu's file and the backed-up Resound file, then compared with what is in place.
    want = merged_corrections(ctx, os.path.join(old, "correction-observations.json"))
    check("correction-observations.json", read_json(at("correction-observations.json")) == want, "%d" % len(want))
    want = merged_suggestions(ctx, os.path.join(old, "folder-suggestions.json"))
    check("folder-suggestions.json", read_json(at("folder-suggestions.json")) == want, "%d" % len(want))
    want = merged_usage(ctx, os.path.join(old, "llm-usage.jsonl"))
    check("llm-usage.jsonl", usage_lines(at("llm-usage.jsonl")) == want, "%d lines" % len(want))
    now = read_json(at("summary-templates.json"), [])
    if ctx.templates == "gugu":
        check("summary templates (GuGu's)", now == converted_templates(ctx), "%d" % len(now))
    else:
        check("summary templates (Resound's kept)", bool(now), "%d" % len(now))
    odd = [t.get("id") for t in now + read_json(os.path.join(archive, "summary-templates.json"), []) if "{me" in t.get("prompt", "")]
    check("no {me} / {me_about} left in any template", not odd, ", ".join(map(str, odd)))

    pa = read_pa(ctx)
    texts = archive_files(ctx, pa)
    bad = [n for n, t in texts.items() if not os.path.exists(os.path.join(archive, n)) or open(os.path.join(archive, n), encoding="utf-8").read() != t]
    bad += sorted(set(visible(archive)) - set(texts))
    check(ARCHIVE, not bad, "different: " + ", ".join(bad) if bad else "%d files, no owner voiceprint" % len(texts))

    if os.path.isdir(os.path.join(ctx.src, "live-asr")):
        pairs, bad, n = path_map(ctx), [], 0
        for rel in walk_files(os.path.join(ctx.src, "live-asr")):
            if "__pycache__" in rel.split("/"):
                continue
            n += 1
            s, d = os.path.join(ctx.src, "live-asr", rel), os.path.join(at("live-asr"), rel)
            if not os.path.lexists(d):
                bad.append(rel)
            elif os.path.islink(s) or os.path.islink(d):
                if digest(s)[:2] != digest(d)[:2]:
                    bad.append(rel)
            else:
                with open(s, "rb") as f, open(d, "rb") as g:
                    x, y = f.read(), g.read()
                if (x if b"\0" in x else relocated(x, pairs)) != y:
                    bad.append(rel)
        check("live-asr files (paths rewritten)", not bad, "different: " + ", ".join(bad[:3]) if bad else "%d files" % n)
        code = "import sys, importlib.metadata as m; print(sys.prefix); print(m.version('mlx-audio'), m.version('mlx-lm'))"
        r = subprocess.run([os.path.join(at("live-asr"), ".venv/bin/python"), "-I", "-B", "-c", code], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        got = r.stdout.decode(errors="replace").split("\n")
        check("live-asr python runs from Resound's folder", r.returncode == 0 and same_path(got[0], os.path.join(at("live-asr"), ".venv")),
              "mlx-audio, mlx-lm " + got[1] if r.returncode == 0 else "exit %d" % r.returncode)
        leftovers += ["live-asr/" + r for r, d in tree_digest(at("live-asr")).items() if d[2]]
    if os.path.isdir(os.path.join(ctx.src, "models/hf")):
        b = tree_digest(at("models/hf"))
        diff, left = compare_trees(tree_digest(os.path.join(ctx.src, "models/hf")), b)
        leftovers += ["models/hf/" + r for r in left]
        check("live transcript models, sha256 each", not diff, diff or "%d files" % len(b))

    bad, n = [], 0
    for d in (os.path.join(ctx.src, "failed"), os.path.join(ctx.src, "failed/dismissed")):
        for name in visible(d):
            p = os.path.join(d, name)
            if name == "dismissed" and os.path.isdir(p):
                continue
            n += 1
            s = tree_digest(p)
            places = [os.path.join(at("failed-recordings"), name), os.path.join(at("failed-recordings"), FROM_GUGU, name)]
            if not any(os.path.exists(q) and not compare_trees(s, tree_digest(q))[0] for q in places):
                bad.append(name)
    check("failed recordings", not bad, "missing: " + ", ".join(bad) if bad else "%d" % n)
    check("speaker model", os.path.exists(ctx.model) and digest(ctx.model)[1] == SPEAKER_MODEL_SHA256, ctx.model)
    for n in ("correction-observations.json", "folder-suggestions.json", "llm-usage.jsonl", "summary-templates.json", ARCHIVE):
        leftovers += [os.path.join(n, r) for r, d in tree_digest(at(n)).items() if d[2]]
    check("no path into GuGu's folder left", not leftovers, ", ".join(leftovers[:5]))

    ok = bool(swap) and os.path.isdir(swap["vault_backup"]) and os.path.exists(os.path.join(old, "index.sqlite"))
    check("backup of the old Resound data", ok, "%d recordings in %s" % (len(manifest_ids(swap["vault_backup"])), swap["vault_backup"]) if ok else "")
    missing = [n for n in UNTOUCHED if not os.path.exists(at(n))]
    check("Resound's own files still there", not missing, "missing: " + ", ".join(missing) if missing else "", warn=True)
    diffs = setting_diffs(ctx, pa["settings"])
    check("settings same as in GuGu", not diffs, "; ".join("%s is %s, GuGu %s" % d for d in diffs), warn=True)

    n = results.count(False)
    out("x %d check(s) failed" % n if n else "all checks passed")
    return 1 if n else 0


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = ap.add_mutually_exclusive_group()
    for m in ("--dry-run", "--run", "--verify"):
        mode.add_argument(m, action="store_true")
    ap.add_argument("--gugu-data", default=LIVE_GUGU, help="GuGu's data folder (holds meetings/ and pa.sqlite)")
    ap.add_argument("--resound-support", default=LIVE_RESOUND)
    ap.add_argument("--vault", default=LIVE_VAULT, help="Resound's vault (VAULT_PATH)")
    ap.add_argument("--speaker-model", default=LIVE_MODEL, help="the file SPEAKER_MODEL points at (only checked)")
    ap.add_argument("--defaults-domain", default=DEFAULTS_DOMAIN, help="domain name, or an absolute .plist path")
    ap.add_argument("--templates", choices=("resound", "gugu"), default="resound",
                    help="resound: keep Resound's current summary templates (default). gugu: use GuGu's with {me} filled in; they "
                         "expect a transcript with speakers and times, which Resound does not send to the model")
    ap.add_argument("--apply-settings", action="store_true", help="also copy the meeting switches into Resound's preferences")
    args = ap.parse_args(argv)
    try:
        ctx = Ctx(args)
        if args.run:
            return run(ctx)
        if args.verify:
            return verify(ctx)
        plan, _ = make_plan(ctx)
        out("dry run: nothing is written")
        for l in plan.lines:
            out(l)
        for w in plan.warnings:
            out("! " + w)
        for b in plan.blockers:
            out("x " + b)
        out("cannot --run yet" if plan.blockers else "ready for --run")
        return 0
    except (MigrationError, OSError, ValueError, sqlite3.Error, subprocess.SubprocessError) as e:
        out("x %s" % e)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
