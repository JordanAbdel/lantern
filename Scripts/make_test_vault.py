#!/usr/bin/env python3
"""Generate the speed-test vault: 10,000 ordinary notes plus 2,000 issues. Same output every run."""
import datetime as dt, json, pathlib, random, sys

NOTES, ISSUES = 10_000, 2_000
root = pathlib.Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else pathlib.Path.home() / "Developer/HubData/TestVault"
root = root.resolve()
if "mobile documents" in str(root).lower():
    sys.exit(f"{root} is in iCloud, where the real vault lives. Refusing.")
if root.exists():
    sys.exit(f"{root} already exists. Move it away first.")
r = random.Random(20261227)
WORDS = """camera lens volume render lighting colour grade tracking stage panel sensor cable network audio
script shot scene edit export review budget travel recipe garden meeting notes search index launcher shortcut window
issue cycle project label filter board article highlight reading daily backup sync vault markdown folder keyboard
fix build test design draft update measure compare café naïve Zürich 東京""".split()
FOLDERS = ["00 Inbox", "10 Projects/Alpha", "10 Projects/Beta", "20 Areas/Work", "20 Areas/Home",
           "30 Resources/Guides", "30 Resources/Research", "40 Archive"]
STATUS = ["Backlog", "Todo", "In Progress", "In Review", "Done", "Canceled", "Duplicate"]
PRIORITY = ["none", "urgent", "high", "medium", "low"]
LABELS = ["bug", "search", "design", "writing", "idea", "chore"]
START = dt.datetime(2026, 1, 1, 9, tzinfo=dt.timezone(dt.timedelta(hours=10)))
words = lambda a, b: " ".join(r.choices(WORDS, k=r.randint(a, b)))
stamp = lambda: START + dt.timedelta(minutes=r.randrange(500_000))
q = lambda s: json.dumps(s, ensure_ascii=False)

def write(rel, text, newline="\n"):
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(text.replace("\n", newline).encode())

for i in range(NOTES):
    fm = ""
    if r.random() < 0.4:
        fm = f"---\ncreated: {stamp():%Y-%m-%d}\ntype: notes\ntags: [{r.choice(LABELS)}]\ncustom_{r.randrange(20)}: keep me\n---\n\n"
    paras = "\n\n".join(words(20, 90) for _ in range(r.randint(1, 8)))
    link = f"\n\nSee [[Note {r.randrange(NOTES):05d}]]." if r.random() < 0.5 else ""
    # Mix in Windows line endings and missing final newlines, as real vaults have.
    write(f"{r.choice(FOLDERS)}/Note {i:05d}.md", f"{fm}# {words(3, 8)}\n\n{paras}{link}" + ("\n" if r.random() < 0.9 else ""),
          "\r\n" if r.random() < 0.05 else "\n")

projects = [f"project-{n:02d}" for n in range(20)]
cycles = [f"2026-{m:02d}" for m in range(1, 13)]
for p in projects:
    write(f"Hub/Projects/{p}.md", f"---\ntype: project\ntitle: {p}\nstatus: In Progress\nstart: 2026-01-01\ntarget: 2027-03-31\n---\n")
for c in cycles:
    write(f"Hub/Cycles/{c}.md", f"---\ntype: cycle\ntitle: {c}\nstart: {c}-01\n---\n")

issues, blocked_by = {}, {}
for n in range(1, ISSUES + 1):
    made, status, title = stamp(), r.choice(STATUS), words(3, 9)
    done = (made + dt.timedelta(days=r.randint(1, 30))).isoformat() if status == "Done" else ""
    ref = lambda chance: q(f"[[HUB-{r.randint(1, n - 1)}]]") if n > 1 and r.random() < chance else ""
    blocks = ref(0.1)
    if blocks:
        blocked_by.setdefault(int(blocks[7:-3]), []).append(n)
    lines = ["---", "type: issue", f"id: HUB-{n}", f"title: {q(title)}", f"aliases: [{q(title)}]", f"status: {status}",
             f"priority: {r.choice(PRIORITY)}", f"estimate: {r.choice(['', 1, 2, 3, 5, 8])}".rstrip(),
             f"labels: [{', '.join(r.sample(LABELS, r.randint(0, 3)))}]", f"project: {q(f'[[{r.choice(projects)}]]')}",
             "milestone:", f"cycle: {q(f'[[{r.choice(cycles)}]]')}", f"parent: {ref(0.15)}".rstrip(),
             f"blocks: [{blocks}]", "blocked_by: []", f"related: [{ref(0.1)}]", "assignee: " + r.choice(["me", "claude"]),
             f"due: {(made + dt.timedelta(days=20)).date() if r.random() < 0.4 else ''}".rstrip(), f"sort: {n * 1024.5}",
             f"created: {made.isoformat()}", f"updated: {made.isoformat()}", f"completed: {done}".rstrip(), "---", "", words(10, 80), ""]
    if r.random() < 0.3:
        lines += ["## Comments", "", f"### {made:%Y-%m-%d %H:%M}", words(5, 30), ""]
    issues[n] = lines
for n, lines in issues.items():
    links = ", ".join(q(f"[[HUB-{b}]]") for b in blocked_by.get(n, []))
    lines[lines.index("blocked_by: []")] = f"blocked_by: [{links}]"
    write(f"Hub/Issues/HUB-{n}.md", "\n".join(lines))
print(root)
