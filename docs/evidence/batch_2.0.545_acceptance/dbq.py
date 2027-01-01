import sqlite3, sys, shutil, os

db = sys.argv[1]
tmp = db + ".ro"
shutil.copyfile(db, tmp)
con = sqlite3.connect(tmp)
cur = con.cursor()
print("user_version =", cur.execute("PRAGMA user_version").fetchone()[0])
print("integrity_check =", cur.execute("PRAGMA integrity_check").fetchone()[0])
tables = [r[0] for r in cur.execute("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")]
want = ["books", "chapters", "book_sources", "cached_chapters", "readRecord", "readRecordDetail",
        "readRecordSession", "readRecordDaily", "bookmarks", "rssArticles"]
for t in want:
    if t in tables:
        n = cur.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0]
        print(f"{t} = {n}")
print("--- all table counts ---")
for t in tables:
    try:
        n = cur.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0]
        if n:
            print(f"  {t} = {n}")
    except Exception as e:
        print(f"  {t} = ERR {e}")
for t in ["readRecord", "readRecordDaily", "readRecordSession", "books", "readRecordDetail"]:
    if t in tables:
        rows = cur.execute(f'SELECT * FROM "{t}"').fetchall()
        print(f"--- {t} rows ---")
        for r in rows:
            print("   ", r)
con.close()
os.remove(tmp)
