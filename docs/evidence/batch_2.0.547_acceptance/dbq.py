import sqlite3, sys, os

TABLES = ["books", "chapters", "readRecord", "readRecordDetail", "readRecordSession", "readRecordDaily", "book_marking"]

def counts(path):
    con = sqlite3.connect(path)
    out = []
    for t in TABLES:
        try:
            n = con.execute("select count(*) from " + t).fetchone()[0]
        except Exception:
            n = "NA"
        out.append(t + "=" + str(n))
    try:
        uv = con.execute("pragma user_version").fetchone()[0]
    except Exception:
        uv = "NA"
    try:
        ic = con.execute("pragma integrity_check").fetchone()[0]
    except Exception:
        ic = "NA"
    con.close()
    print(" ".join(out))
    print("user_version=%s integrity=%s" % (uv, ic))

def markings(path):
    con = sqlite3.connect(path)
    try:
        rows = con.execute("select bookName, chapterIndex, startIndex, endIndex, color, style, note from book_marking order by id desc limit 5").fetchall()
    except Exception as e:
        print("ERR " + str(e))
        rows = []
    for r in rows:
        print("|".join("" if v is None else str(v) for v in r))
    print("n=%d" % len(rows))
    con.close()

def tables(path):
    con = sqlite3.connect(path)
    for (n,) in con.execute("select name from sqlite_master where type='table' order by name"):
        try:
            c = con.execute("select count(*) from " + n).fetchone()[0]
        except Exception:
            c = "NA"
        print(n + "=" + str(c))
    con.close()

if __name__ == "__main__":
    cmd = sys.argv[1]
    p = sys.argv[2]
    if cmd == "counts":
        counts(p)
    elif cmd == "markings":
        markings(p)
    elif cmd == "tables":
        tables(p)
