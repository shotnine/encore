#!/usr/bin/env python3
"""Copies every voice memo from an iPhone into Encore, with names and dates, using a Linux computer.

    voice-memos-from-iphone.py backup  <backup folder>            1. back up the connected iPhone
    voice-memos-from-iphone.py extract <backup folder> <memos>    2. take the voice memos out of it
    voice-memos-from-iphone.py send    <memos>                    3. copy them into Encore on the iPhone

Needs libimobiledevice and ifuse, and Encore installed on the iPhone. The backup is of the whole
iPhone, because iOS offers nothing smaller: it can take a long time and as much space as the iPhone
uses, and it holds private data. Delete it when you're done. Memos in Recently Deleted are left out.
"""
import json, os, plistlib, shutil, sqlite3, subprocess, sys, tempfile
from pathlib import Path

APP = "com.shotnine.encore"
EPOCH = 978307200  # Apple counts seconds from 2001
AUDIO = {".m4a", ".qta", ".caf", ".wav", ".mp3", ".aac"}


def stop(msg):
    sys.exit(f"{msg}")


def need(tool):
    if not shutil.which(tool):
        stop(f"{tool} isn't installed.")


def device():
    need("idevice_id")
    ids = subprocess.run(["idevice_id", "-l"], capture_output=True, text=True).stdout.split()
    if not ids:
        stop("No iPhone found. Connect it with a cable, unlock it and tap Trust.")
    if len(ids) > 1:
        stop("More than one device is connected. Leave only the iPhone.")
    return ids[0]


def backup(folder):
    need("idevicebackup2")
    udid = device()
    folder.mkdir(parents=True, exist_ok=True)
    print(f"{shutil.disk_usage(folder).free / 1e9:.0f} GB free in {folder}. Enter the passcode on the iPhone if it asks.")
    r = subprocess.run(["idevicebackup2", "-u", udid, "backup", "--full", str(folder)])
    if r.returncode:
        stop("The backup didn't finish.")
    print(f"Backed up. Next: extract {folder} <memos folder>")


def find_backup(folder):
    found = [p.parent for p in [folder / "Manifest.db", *folder.glob("*/Manifest.db")] if p.is_file()]
    if len(found) != 1:
        stop(f"Expected one backup in {folder}, found {len(found)}.")
    info = found[0] / "Manifest.plist"
    if info.is_file() and plistlib.loads(info.read_bytes()).get("IsEncrypted"):
        stop("This backup is encrypted, so the memos can't be read. Turn encryption off "
             "(idevicebackup2 -i encryption off, with the backup password) and back up again.")
    return found[0]


def memo_names(db_files):
    """File name -> (title, unix date, deleted) from Voice Memos' own database."""
    with tempfile.TemporaryDirectory() as tmp:
        for name, src in db_files.items():  # the -wal file holds the newest changes
            shutil.copyfile(src, Path(tmp) / name)
        main = Path(tmp) / "CloudRecordings.db"
        if not main.is_file():
            return {}
        db = sqlite3.connect(main)
        try:
            have = {c[1] for c in db.execute("PRAGMA table_info(ZCLOUDRECORDING)")}
            if "ZPATH" not in have:
                return {}
            col = lambda c: c if c in have else "NULL"
            rows = db.execute(f"SELECT ZPATH, {col('ZENCRYPTEDTITLE')}, {col('ZCUSTOMLABEL')}, {col('ZDATE')}, {col('ZEVICTIONDATE')} "
                              "FROM ZCLOUDRECORDING WHERE ZPATH IS NOT NULL").fetchall()
        finally:
            db.close()
    out = {}
    for path, title, label, date, evicted in rows:
        text = next((t for t in (title, label) if isinstance(t, str) and t.strip()), None)
        out[os.path.basename(path)] = (text, date + EPOCH if isinstance(date, (int, float)) else None, evicted is not None)
    return out


def extract(folder, out):
    root = find_backup(folder)
    db = sqlite3.connect(f"{(root / 'Manifest.db').resolve().as_uri()}?mode=ro", uri=True)
    rows = db.execute("SELECT fileID, relativePath FROM Files WHERE flags = 1 AND "
                      "(domain LIKE '%VoiceMemos%' OR (domain = 'MediaDomain' AND relativePath LIKE 'Media/Recordings/%'))").fetchall()
    db.close()
    audio, dbs = {}, {}
    for fid, rel in rows:
        name, src = os.path.basename(rel), root / fid[:2] / fid
        if not src.is_file():
            continue
        if os.path.splitext(name)[1].lower() in AUDIO:
            audio[name] = src
        elif name.startswith("CloudRecordings.db"):
            dbs[name] = src
    if not audio:
        stop("There are no voice memos in this backup. If they sync with iCloud, open Voice Memos on the iPhone, "
             "let them download, and back up again.")
    names = memo_names(dbs)
    if not names:
        print("Voice Memos' list of names wasn't found: the files keep their own names.")
    out.mkdir(parents=True, exist_ok=True)
    sidecar, copied, deleted = {}, 0, 0
    for name, src in sorted(audio.items()):
        title, date, gone = names.get(name, (None, None, False))
        if gone:
            deleted += 1
            continue
        target = out / name
        if not (target.is_file() and target.stat().st_size == src.stat().st_size):
            shutil.copyfile(src, target)
        if date:
            os.utime(target, (date, date))
        sidecar[name] = {k: v for k, v in (("title", title), ("date", date)) if v is not None}
        copied += 1
    (out / "voice-memos.json").write_text(json.dumps(sidecar, ensure_ascii=False, indent=1))
    print(f"{copied} voice memos in {out}" + (f" ({deleted} from Recently Deleted left out)" if deleted else ""))
    missing = [n for n, (_, _, gone) in names.items() if n not in audio and not gone]
    if missing:
        print(f"{len(missing)} more are listed but weren't in the backup. They're probably only in iCloud: play them once on the iPhone, then back up again.")


def send(memos):
    need("ifuse"); need("fusermount3" if shutil.which("fusermount3") else "fusermount")
    if not (memos / "voice-memos.json").is_file():
        stop(f"{memos} doesn't look like the folder made by extract.")
    udid = device()
    mount = Path(tempfile.mkdtemp(prefix="encore-"))
    if subprocess.run(["ifuse", "--udid", udid, "--documents", APP, str(mount)]).returncode:
        mount.rmdir()
        stop("Encore's folder couldn't be opened. Is Encore installed and the iPhone unlocked?")
    try:
        # Names and dates go first, so they're there when Encore finds the files.
        side = mount / "voice-memos.json"
        old = json.loads(side.read_text()) if side.is_file() else {}
        side.write_text(json.dumps({**old, **json.loads((memos / "voice-memos.json").read_text())}, ensure_ascii=False))
        files = [p for p in sorted(memos.iterdir()) if p.suffix.lower() in AUDIO]
        for n, p in enumerate(files, 1):
            target = mount / p.name
            if not (target.exists() and target.stat().st_size == p.stat().st_size):
                shutil.copyfile(p, target)
            print(f"\r{n} of {len(files)}", end="", flush=True)
        print("\nDone. Open Encore and it starts sorting.")
    finally:
        subprocess.run(["fusermount3" if shutil.which("fusermount3") else "fusermount", "-u", str(mount)])
        if not os.path.ismount(mount):
            mount.rmdir()


def main():
    a = sys.argv[1:]
    if a[:1] == ["backup"] and len(a) == 2: backup(Path(a[1]).expanduser())
    elif a[:1] == ["extract"] and len(a) == 3: extract(Path(a[1]).expanduser(), Path(a[2]).expanduser())
    elif a[:1] == ["send"] and len(a) == 2: send(Path(a[1]).expanduser())
    else: stop(__doc__)


if __name__ == "__main__":
    main()
