"""Regenerate the recorded Docling JSON fixtures (tests/fixtures/docling/*.json).

Run:  HF_HUB_OFFLINE=1 docling/.venv/bin/python -I tests/fixtures/docling/make_fixtures.py
      ... --keep-samples DIR   only writes the generated sample files to DIR (no server, no JSON rewrite)

Generates harmless samples in a temp dir, starts its own loopback docling-serve (clean env, cwd and
scratch inside the temp dir so it never sees the repo's .env), records each conversion through the
same async API Open WebUI uses, and writes the result's document.json_content next to this script.
"""
import argparse, json, os, re, secrets, shutil, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
PORT = 8064
KEY = secrets.token_hex(32)  # throwaway


def make_pptx(path, slides, notes=None, blank=()):
    from pptx import Presentation
    prs = Presentation()
    for i in range(1, slides + 1):
        s = prs.slides.add_slide(prs.slide_layouts[1])  # title + body
        if i in blank:
            continue
        s.shapes.title.text = f'S{i} title'
        s.placeholders[1].text = f'S{i} body'
        if notes and i in notes:
            s.notes_slide.notes_text_frame.text = notes[i]
    prs.save(path)


def make_xlsx(path):
    from openpyxl import Workbook
    wb = Workbook()
    for n, name in enumerate('ABC'):
        ws = wb.active if n == 0 else wb.create_sheet()
        ws.title = name
        c = name.lower()
        ws['A1'], ws['B1'], ws['A2'], ws['B2'] = f'{c}1', f'{c}2', f'{c}3', f'{c}4'
    wb.save(path)


def make_text_pdf(path):
    pages = ['Page one: the orange cat sleeps.', 'Page two: revenue grew 12 percent in Q3.',
             'Page three: the blue whale sings.']
    txt = Path(path).with_suffix('.txt')
    txt.write_text('\f'.join(pages))
    with open(path, 'wb') as out:
        subprocess.run(['cupsfilter', '-m', 'application/pdf', str(txt)], stdout=out,
                       stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, check=True)
    txt.unlink()


def make_cross_pdf(path):
    # one paragraph over 3 pages (150 lines of 10 tokens; cupsfilter fits 62 lines a page). Docling merges text across
    # a page break only when the page ends in a lowercase letter and the next starts with a Latin one: hence "w0001x".
    txt = Path(path).with_suffix('.txt')
    txt.write_text('\n'.join(' '.join(f'w{i * 10 + j + 1:04d}x' for j in range(10)) for i in range(150)))
    with open(path, 'wb') as out:
        subprocess.run(['cupsfilter', '-m', 'application/pdf', str(txt)], stdout=out,
                       stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, check=True)
    txt.unlink()


def make_scan_pdf(path):
    from PIL import Image, ImageDraw, ImageFont
    font = ImageFont.load_default(size=44)
    imgs = []
    for line in ('Scanned page one: the green frog jumps.', 'Scanned page two: total cost 4500 euro.'):
        im = Image.new('RGB', (1700, 400), 'white')
        ImageDraw.Draw(im).text((40, 150), line, fill='black', font=font)
        imgs.append(im)
    imgs[0].save(path, save_all=True, append_images=imgs[1:], resolution=150)


def samples(d):
    d = Path(d)
    out = {'deck5_pptx': d / 'deck5.pptx', 'book3_xlsx': d / 'book3.xlsx', 'text3_pdf': d / 'text3.pdf',
           'scan2_pdf': d / 'scan2.pdf', 'blank_pptx': d / 'blank.pptx', 'cross3_pdf': d / 'cross3.pdf'}
    make_pptx(out['deck5_pptx'], 5, notes={3: 'S3 note'})
    make_xlsx(out['book3_xlsx'])
    make_text_pdf(out['text3_pdf'])
    make_scan_pdf(out['scan2_pdf'])
    make_pptx(out['blank_pptx'], 3, blank=(2,))
    make_cross_pdf(out['cross3_pdf'])
    return out


def record(path):
    import requests
    h = {'X-Api-Key': KEY}
    url = f'http://127.0.0.1:{PORT}'
    with open(path, 'rb') as f:
        r = requests.post(f'{url}/v1/convert/file/async', headers=h,
                          files={'files': (path.name, f, 'application/octet-stream')},
                          data={'image_export_mode': 'placeholder', 'md_page_break_placeholder': '\f',
                                'to_formats': ['md', 'json'], 'ocr_engine': 'ocrmac',
                                'ocr_lang': ['ar-SA', 'en-US']})
    while r.ok and r.json()['task_status'] in ('pending', 'started'):
        time.sleep(1)
        r = requests.get(f'{url}/v1/status/poll/{r.json()["task_id"]}', headers=h)
    r.raise_for_status()
    tid = r.json()['task_id']
    res = requests.get(f'{url}/v1/result/{tid}', headers=h)
    res.raise_for_status()
    res = res.json()
    assert res.get('status') == 'success', res.get('status')
    return res['document']['json_content']


def cross_pages(pdf):
    """{page: [first token, last token]} read from the PDF itself, independent of Docling"""
    import pypdfium2
    out = {}
    for n, page in enumerate(pypdfium2.PdfDocument(str(pdf)), 1):
        toks = re.findall(r'w\d{4}x', page.get_textpage().get_text_range())
        out[str(n)] = [toks[0], toks[-1]]
    return out


def serve(tmp):
    scratch = tmp / 'scratch'
    (scratch / 'tmp').mkdir(parents=True)
    work = tmp / 'cwd'
    work.mkdir()
    env = {  # never the caller's environment
        'HOME': os.environ['HOME'], 'PATH': '/usr/bin:/bin',
        'DOCLING_SERVE_API_KEY': KEY,
        'DOCLING_SERVE_ARTIFACTS_PATH': str(REPO / 'docling' / 'models'),
        'DOCLING_SERVE_SCRATCH_PATH': str(scratch), 'TMPDIR': str(scratch / 'tmp'),
        'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1', 'HF_HUB_DISABLE_TELEMETRY': '1',
        'DOCLING_SERVE_ENABLE_UI': 'false', 'DOCLING_SERVE_ENABLE_REMOTE_SERVICES': 'false',
        'DOCLING_SERVE_LOG_LEVEL': 'WARNING', 'DOCLING_SERVE_ENABLE_CALLBACKS': 'false',
        'DOCLING_SERVE_CORS_ORIGINS': '["http://127.0.0.1:8060"]',
    }
    exe = Path(sys.executable).parent / 'docling-serve'
    log = open(tmp / 'serve.log', 'wb')
    return subprocess.Popen([str(exe), 'run', '--host', '127.0.0.1', '--port', str(PORT)], cwd=work, env=env,
                            stdin=subprocess.DEVNULL, stdout=log, stderr=log)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--keep-samples', metavar='DIR')
    args = ap.parse_args()
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        files = samples(tmp)
        if args.keep_samples:
            dest = Path(args.keep_samples)
            dest.mkdir(parents=True, exist_ok=True)
            for p in files.values():
                shutil.copy(p, dest / p.name)
            return
        import requests
        proc = serve(tmp)
        try:
            for _ in range(120):
                try:
                    if requests.get(f'http://127.0.0.1:{PORT}/health', timeout=2).ok:
                        break
                except requests.RequestException:
                    pass
                if proc.poll() is not None:
                    sys.exit(f'docling-serve exited early, see {tmp}/serve.log')
                time.sleep(1)
            else:
                sys.exit('docling-serve not healthy after 120 s')
            for name, p in files.items():
                js = record(p)
                if name == 'cross3_pdf':
                    if not any(len({e['page_no'] for e in t.get('prov', [])}) == 3 for t in js['texts']):
                        sys.exit('cross3_pdf: no text item spans 3 pages, the fixture would not exercise the split')
                    (HERE / 'cross3_pdf_pages.json').write_text(json.dumps(cross_pages(p), indent=1) + '\n')
                (HERE / f'{name}.json').write_text(json.dumps(js, indent=1, ensure_ascii=False, sort_keys=True) + '\n')
                print('wrote', name)
        finally:
            proc.terminate()
            try:
                proc.wait(15)
            except subprocess.TimeoutExpired:
                proc.kill()


if __name__ == '__main__':
    main()
