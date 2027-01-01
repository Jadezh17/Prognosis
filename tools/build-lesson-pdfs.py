"""Builds Notes + Practice PDFs into resources/ from the private lesson files in content-src/.
Setup once (in the repo folder):  npm i katex@0.16   and   pip install playwright && playwright install chromium
Run:  python3 tools/build-lesson-pdfs.py physics [lesson numbers]
      python3 tools/build-lesson-pdfs.py maths [lesson numbers]
      python3 tools/build-lesson-pdfs.py biology [lesson numbers]    (no numbers = all lessons)
Then upload the new PDFs to Supabase > Storage > resources.
"""
import importlib.util, pathlib, sys, html, tempfile
from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).resolve().parent.parent / 'content-src'
OUT = ROOT.parent / 'resources'; OUT.mkdir(exist_ok=True)
SUBJ = {'physics': dict(dir='physics-lessons', prefix='Phys', name='Physics'), 'maths': dict(dir='maths-lessons', prefix='Math', name='Mathematics'), 'biology': dict(dir='biology-lessons', prefix='Bio', name='Biology')}
S = SUBJ['physics']
KATEX = (ROOT.parent / 'node_modules/katex/dist').as_uri()

CSS = r"""
@page{size:A4;margin:16mm 15mm 16mm 15mm}
*{box-sizing:border-box}
body{font-family:Inter,"Helvetica Neue",Arial,sans-serif;color:#1f2933;font-size:10.6pt;line-height:1.55;margin:0}
h1{font-size:23pt;letter-spacing:-.02em;margin:0 0 8px;color:#111827}
h2{font-size:14.5pt;margin:26px 0 10px;padding-bottom:6px;border-bottom:2px solid #111827;color:#111827;break-after:avoid}
h3{font-size:11.5pt;margin:18px 0 6px;color:#1d4ed8;break-after:avoid}
p{margin:6px 0 8px}
.meta{font-size:9.6pt;color:#4b5563;margin-bottom:14px}.meta b{color:#111827}
.exec{background:#eef4ff;border-left:4px solid #2563eb;padding:12px 16px;border-radius:6px;margin:12px 0 18px}
.exec b:first-child{color:#1d4ed8}
hr.sep{border:0;border-top:1px solid #d1d5db;margin:18px 0}
table{border-collapse:collapse;width:100%;margin:8px 0 12px;font-size:9.8pt;break-inside:auto}
th{background:#f3f4f6;text-align:left;padding:7px 10px;border:1px solid #d1d5db}
td{padding:7px 10px;border:1px solid #e5e7eb;vertical-align:top}
tr{break-inside:avoid}
td:first-child{font-weight:600;width:28%}
table.review td:first-child{font-weight:400;width:32%}
table.review{break-inside:avoid}
h2{break-after:avoid-page}
.key{background:#f0fdf4;border-left:4px solid #16a34a;padding:10px 16px;border-radius:6px;margin:12px 0;break-inside:avoid}
.key .t{font-weight:700;margin-bottom:4px}
.note{background:#fffbeb;border-left:4px solid #d97706;padding:9px 14px;border-radius:6px;margin:10px 0;break-inside:avoid;font-size:10pt}
figure{margin:12px 0 14px;text-align:center;break-inside:avoid}
figure svg{max-width:100%;height:auto}
figcaption{font-size:8.8pt;color:#6b7280;font-style:italic;margin-top:4px;padding:0 30px}
ol,ul{margin:4px 0 8px;padding-left:22px}li{margin:2px 0}
.step{font-weight:700;margin:12px 0 4px}
.trap{border:1px solid #fecaca;background:#fff5f5;border-radius:6px;padding:9px 14px;margin:8px 0;break-inside:avoid}
.trap b{color:#b91c1c}
.trap .fix b{color:#15803d}
/* practice */
.intro{color:#6b7280;font-size:9.8pt;margin:6px 0 14px}
.q{border:1px solid #e5e7eb;border-radius:10px;padding:12px 16px;margin:0 0 12px;break-inside:avoid}
.qh{display:flex;align-items:center;gap:10px;margin-bottom:6px}
.qn{color:#1d4ed8;font-weight:700}
.tag{font-size:7.6pt;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:#1d4ed8;background:#eef4ff;border:1px solid #bfdbfe;border-radius:999px;padding:2px 9px}
.stem{font-weight:600;margin:4px 0 8px}
.opt{display:flex;gap:14px;margin:3px 0}.opt b{color:#1d4ed8;width:12px}
.ans{background:#f0fdf4;border-left:4px solid #16a34a;border-radius:6px;padding:12px 16px}
.ans p{margin:0 0 8px}.ans .a{color:#15803d;font-weight:700}
.katex{font-size:1.04em}
"""

def load(n):
    f = ROOT / S['dir'] / f'l{n:02d}.py'
    spec = importlib.util.spec_from_file_location(f.stem, f); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m.L

def page(title, body):
    return f"""<!doctype html><html><head><meta charset="utf-8"><title>{html.escape(title)}</title>
<link rel="stylesheet" href="{KATEX}/katex.min.css"><style>{CSS}</style>
<script src="{KATEX}/katex.min.js"></script><script src="{KATEX}/contrib/auto-render.min.js"></script></head>
<body>{body}<script>renderMathInElement(document.body,{{delimiters:[{{left:'$$',right:'$$',display:true}},{{left:'$',right:'$',display:false}}],throwOnError:true}});document.body.dataset.ok=1</script></body></html>"""

def notes_html(L):
    b = f"""<h1>{L['title']}</h1>
<div class="meta"><b>Discipline:</b> {S['name']} &nbsp;|&nbsp; <b>Core Focus:</b> {L['focus']} &nbsp;|&nbsp; <b>Estimated Study Time:</b> {L['time']}</div>
<div class="exec"><b>Executive summary.</b> {L['summary']}</div><hr class="sep">{L['body']}"""
    return page(L['title'], b)

def practice_html(L):
    qs = L['practice']; assert len(qs) == 10, (L['title'], len(qs))
    b = f"""<h1>{L['title']} — Practice Questions</h1>
<div class="meta"><b>Discipline:</b> {S['name']} &nbsp;|&nbsp; <b>Format:</b> 10 multiple-choice questions with worked solutions &nbsp;|&nbsp; <b>Level:</b> GAMSAT Section 3</div>
<p class="intro">Attempt every question before checking the worked solutions on the final page. No calculator: round sensibly and estimate. {L.get('given','')}</p><hr class="sep">"""
    for i, q in enumerate(qs, 1):
        assert q['ans'] in 'ABCD' and len(q['opts']) == 4
        b += f'<div class="q"><div class="qh"><span class="qn">Q{i}</span><span class="tag">{q["tag"]}</span></div><div class="stem">{q["q"]}</div>'
        b += ''.join(f'<div class="opt"><b>{L_}</b><span>{o}</span></div>' for L_, o in zip('ABCD', q['opts'])) + '</div>'
    b += '<h2 style="break-before:page">Answers &amp; Worked Solutions</h2><div class="ans">'
    for i, q in enumerate(qs, 1):
        o = q['opts']['ABCD'.index(q['ans'])]
        b += f'<p><span class="a">Q{i} — {q["ans"]} ({o}).</span> {q["sol"]}</p>'
    b += '</div>'
    return page(L['title'] + ' — Practice Questions', b)

def render(pw, htmltext, pdfpath, title):
    tmp = pathlib.Path(tempfile.gettempdir()) / (pdfpath.stem + '.html'); tmp.write_text(htmltext)
    pg = pw.new_page(); pg.goto(tmp.as_uri()); pg.wait_for_selector('body[data-ok]', timeout=10000)
    hdr = f'<div style="font-size:7.5px;width:100%;padding:0 15mm;color:#6b7280;display:flex;justify-content:space-between"><span>Prognosis Prep · GAMSAT® Section 3 {S["name"]}</span><span>{html.escape(title)}</span></div>'
    ftr = '<div style="font-size:7.5px;width:100%;padding:0 15mm;color:#6b7280;display:flex;justify-content:space-between"><span>© Prognosis Prep. For personal study only.</span><span><span class="pageNumber"></span>/<span class="totalPages"></span></span></div>'
    pg.pdf(path=str(pdfpath), format='A4', print_background=True, display_header_footer=True, header_template=hdr, footer_template=ftr,
           margin={'top': '16mm', 'bottom': '16mm', 'left': '15mm', 'right': '15mm'})
    pg.close(); tmp.unlink()

if __name__ == '__main__':
    args = sys.argv[1:]
    if args and args[0] in SUBJ: S = SUBJ[args.pop(0)]
    nums = [int(x) for x in args] or sorted(int(p.stem[1:]) for p in (ROOT / S['dir']).glob('l*.py'))
    with sync_playwright() as p:
        br = p.chromium.launch()
        for n in nums:
            L = load(n)
            render(br, notes_html(L), OUT / f"{S['prefix']}{n}_Notes.pdf", L['title'])
            render(br, practice_html(L), OUT / f"{S['prefix']}{n}_Practice.pdf", L['title'] + ' — Practice Questions')
            print('built', n, L['title'])
        br.close()
