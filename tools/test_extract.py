"""Checks `extract` against a made-up backup: python3 tools/test_extract.py"""
import json, plistlib, sqlite3, subprocess, sys, tempfile
from pathlib import Path
tool = Path(__file__).with_name("voice-memos-from-iphone.py")
with tempfile.TemporaryDirectory() as t:
    b = Path(t) / "backup" / "UDID"; b.mkdir(parents=True)
    dom = "AppDomainGroup-group.com.apple.VoiceMemos.shared"
    rec = sqlite3.connect(Path(t) / "cr.db")
    rec.execute("CREATE TABLE ZCLOUDRECORDING (ZPATH TEXT, ZENCRYPTEDTITLE TEXT, ZCUSTOMLABEL TEXT, ZDATE REAL, ZEVICTIONDATE REAL)")
    rec.executemany("INSERT INTO ZCLOUDRECORDING VALUES (?,?,?,?,?)", [
        ("20200101 120000-AA.m4a", "Kitchen été", "2020", 599572800.0, None), ("20210101 120000-BB.m4a", None, "Old", 631195200.0, 700000000.0),
        ("20220101 120000-CC.m4a", None, "Only in iCloud", 662731200.0, None)])
    rec.commit(); rec.close()
    m = sqlite3.connect(b / "Manifest.db")
    m.execute("CREATE TABLE Files (fileID TEXT, domain TEXT, relativePath TEXT, flags INTEGER, file BLOB)")
    def put(fid, domain, rel, data):
        (b / fid[:2]).mkdir(exist_ok=True); (b / fid[:2] / fid).write_bytes(data)
        m.execute("INSERT INTO Files VALUES (?,?,?,1,NULL)", (fid, domain, rel))
    put("aa01", dom, "Recordings/20200101 120000-AA.m4a", b"one"); put("bb02", dom, "Recordings/20210101 120000-BB.m4a", b"two")
    put("cc03", dom, "Recordings/CloudRecordings.db", (Path(t) / "cr.db").read_bytes()); put("dd04", "CameraRollDomain", "Media/x.m4a", b"no")
    m.commit(); m.close()
    out = Path(t) / "memos"
    run = lambda: subprocess.run([sys.executable, tool, "extract", b.parent, out], capture_output=True, text=True)
    (b / "Manifest.plist").write_bytes(plistlib.dumps({"IsEncrypted": True}))
    r = run(); assert r.returncode and "encrypted" in r.stderr, r
    (b / "Manifest.plist").write_bytes(plistlib.dumps({"IsEncrypted": False}))
    r = run(); assert r.returncode == 0, r.stderr
    assert sorted(p.name for p in out.iterdir()) == ["20200101 120000-AA.m4a", "voice-memos.json"], list(out.iterdir())
    side = json.loads((out / "voice-memos.json").read_text())
    assert side == {"20200101 120000-AA.m4a": {"title": "Kitchen été", "date": 1577880000.0}}, side
    assert "1 from Recently Deleted" in r.stdout and "1 more are listed" in r.stdout, r.stdout
print("All good")
