# CI only: prints the crashing thread of every Tidy crash report, newest last.
import glob, json, os
for f in sorted(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/Tidy*.ips")), key=os.path.getmtime):
    with open(f) as h:
        h.readline()
        r = json.load(h)
    print("CRASH", os.path.basename(f), r.get("exception", {}).get("type"), json.dumps(r.get("asi", {})))
    images = r["usedImages"]
    for x in r["threads"][r["faultingThread"]]["frames"][:40]:
        line = f"{x['sourceFile']}:{x.get('sourceLine')}" if "sourceFile" in x else ""
        print("  ", images[x["imageIndex"]].get("name"), x.get("symbol", hex(x["imageOffset"])), "+", x.get("symbolLocation", 0), line)
