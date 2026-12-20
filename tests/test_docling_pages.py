"""Tests for openwebui/docling-pages.patch (page-numbered chunks from Docling's JSON).

Run:  docling/.venv/bin/python -I tests/test_docling_pages.py -v
Always works on temp copies of the installed Open WebUI files: reverse an applied patch first (per file,
only where the marker is present), then apply the patch FILE, so the file under test is the patch, never
stale installed code. Nothing from Open WebUI is imported (that would touch DATA_DIR).
"""
import ast, glob, json, logging, re, shutil, subprocess, tempfile, unittest
from pathlib import Path
from types import SimpleNamespace

REPO = Path(__file__).resolve().parent.parent
PATCH = REPO / 'openwebui' / 'docling-pages.patch'
FIX = REPO / 'tests' / 'fixtures' / 'docling'
MARKER = '# local-ai-stack: docling-pages'
LOADER = 'open_webui/retrieval/loaders/main.py'
ROUTER = 'open_webui/routers/retrieval.py'

_tmp = None
_src = {}


def _patch(*args):
    r = subprocess.run(['patch', *args], stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f'patch {" ".join(args)} failed: {r.stdout}{r.stderr}')


def _split_patch(text):
    """{relative path: that file's part of the patch}"""
    parts, cur = {}, None
    for line in text.splitlines(keepends=True):
        if line.startswith('--- a/'):
            cur = line[6:].split('\t')[0].strip()
            parts[cur] = ''
        if cur is not None:
            parts[cur] += line
    return parts


def setUpModule():
    global _tmp
    site = Path(glob.glob(str(REPO / 'openwebui/.venv/lib/python3.*/site-packages'))[0])
    _tmp = tempfile.TemporaryDirectory()
    tmp = Path(_tmp.name)
    parts = _split_patch(PATCH.read_text())  # missing patch file -> FileNotFoundError (red)
    for rel in (LOADER, ROUTER):
        (tmp / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(site / rel, tmp / rel)
        if any(l == MARKER for l in (tmp / rel).read_text().splitlines()):
            part = tmp / (rel.replace('/', '_') + '.rev')
            part.write_text(parts[rel])
            try:
                _patch('-R', '-F0', '-p1', '-d', str(tmp), '-i', str(part))
            except RuntimeError as e:
                raise RuntimeError('installed patch differs from patch file') from e
    _patch('-N', '-F0', '-p1', '-d', str(tmp), '-i', str(PATCH))
    for rel in (LOADER, ROUTER):
        _src[rel] = (tmp / rel).read_text()


def tearDownModule():
    _tmp.cleanup()


def extract(rel, name):
    src = _src[rel]
    for node in ast.parse(src).body:
        if isinstance(node, (ast.FunctionDef, ast.ClassDef)) and node.name == name:
            return ast.get_source_segment(src, node)
    raise AssertionError(f'{name} not found in patched {rel}')


def load_docling_pages():
    ns = {}
    exec(extract(LOADER, 'docling_pages'), ns)  # empty namespace: stdlib-only, no imports outside its body
    return ns['docling_pages']


class Doc:  # stand-in for langchain Document
    def __init__(self, page_content='', metadata=None):
        self.page_content, self.metadata = page_content, metadata or {}


def fixture(name):
    return json.loads((FIX / f'{name}.json').read_text())


def pages(name):
    return load_docling_pages()(fixture(name))


# ---- synthetic Docling JSON helpers -------------------------------------------------------------
def text(t, page=None, layer='body', **kw):
    n = {'text': t, 'content_layer': layer, 'children': [], **kw}
    if page is not None:
        n['prov'] = [{'page_no': page}]
    return n


def spans(t, *provs):
    """a body text item whose prov lists (page_no, charspan) entries"""
    n = text(t)
    n['prov'] = [{'page_no': p, 'charspan': list(cs)} for p, cs in provs]
    return n


def ref(coll, i):
    return {'$ref': f'#/{coll}/{i}'}


def doc(texts, children=None, **colls):
    return {'body': {'children': children if children is not None else [ref('texts', i) for i in range(len(texts))]},
            'texts': texts, **colls}


class FakeResp:
    ok = True

    def __init__(self, data):
        self.data = data

    def json(self):
        return self.data


class FakeRequests:
    def __init__(self, md, js):
        self.md, self.js = md, js

    def post(self, url, **kw):
        return FakeResp({'task_status': 'pending', 'task_id': 't1'})

    def get(self, url, **kw):
        if '/v1/status/poll/' in url:
            return FakeResp({'task_status': 'success', 'task_id': 't1'})
        document = {'md_content': self.md}
        if self.js is not None:
            document['json_content'] = self.js
        return FakeResp({'status': 'success', 'document': document})


def run_loader(md, js, mime_type=None):
    ns = {'Document': Doc, 'os': __import__('os'), 'time': SimpleNamespace(sleep=lambda s: None),
          'log': logging.getLogger('t'), 'AIOHTTP_CLIENT_SESSION_SSL': True,
          'docling_pages': load_docling_pages(), 'requests': FakeRequests(md, js)}
    exec(extract(LOADER, 'DoclingLoader'), ns)
    with tempfile.NamedTemporaryFile(suffix='.bin') as f:
        return ns['DoclingLoader']('http://127.0.0.1:8070', file_path=f.name, mime_type=mime_type).load()


class DoclingPages(unittest.TestCase):
    def test_pptx_slides(self):
        p = pages('deck5_pptx')
        self.assertEqual([i for i, _ in p], [0, 1, 2, 3, 4])
        for i, t in p:
            self.assertIn(f'S{i+1} title', t)
            self.assertIn(f'S{i+1} body', t)
            self.assertNotIn(f'S{i+2} title', t)

    def test_xlsx_sheets(self):
        p = pages('book3_xlsx')
        self.assertEqual([i for i, _ in p], [0, 1, 2])
        self.assertIn('a1', p[0][1])
        self.assertIn('b1', p[1][1])
        self.assertIn('c1', p[2][1])
        self.assertIn('| a1', p[0][1])

    def test_pdf_pages(self):
        p = pages('text3_pdf')
        self.assertEqual([i for i, _ in p], [0, 1, 2])
        self.assertIn('orange cat', p[0][1])
        self.assertIn('revenue grew 12', p[1][1])
        self.assertIn('blue whale', p[2][1])

    def test_scanned_pdf(self):
        p = pages('scan2_pdf')
        self.assertEqual([i for i, _ in p], [0, 1])
        self.assertIn('green frog', p[0][1])
        self.assertIn('4500', p[1][1])

    def test_speaker_notes_on_their_slide(self):
        p = pages('deck5_pptx')
        self.assertIn('Notes: S3 note', p[2][1])
        self.assertNotIn('S3 note', p[1][1] + p[3][1])

    def test_blank_slide_keeps_numbers(self):
        self.assertEqual([i for i, _ in pages('blank_pptx')], [0, 2])

    def test_unpaged_pieces_get_no_page(self):
        d = doc([text('A', 1), text('B')])
        self.assertEqual(load_docling_pages()(d), [(0, 'A'), (None, 'B')])

    def test_cross_page_piece_gets_no_page(self):
        b = text('B')
        b['prov'] = [{'page_no': 1}, {'page_no': 2}]
        self.assertEqual(load_docling_pages()(doc([text('A', 1), b])), [(0, 'A'), (None, 'B')])

    def test_table_footnote(self):
        table = {'content_layer': 'body', 'label': 'table', 'children': [ref('texts', 1), ref('texts', 2)],
                 'captions': [ref('texts', 1)], 'footnotes': [ref('texts', 2)], 'prov': [{'page_no': 1}],
                 'data': {'grid': [[{'text': 'h1'}, {'text': 'h2'}], [{'text': 'x|y'}, {'text': 'c\nd'}]]}}
        d = doc([text('A', 1), text('CAP', 1), text('FOOT', 1)],
                children=[ref('texts', 0), ref('tables', 0)], tables=[table])
        (idx, t), = load_docling_pages()(d)
        self.assertEqual(idx, 0)
        self.assertEqual((t.count('CAP'), t.count('FOOT')), (1, 1))
        self.assertLess(t.index('CAP'), t.index('| h1'))
        self.assertLess(t.index('| h1'), t.index('FOOT'))
        self.assertIn('| h1 | h2 |', t)
        self.assertIn('|---|', t)
        self.assertIn('x\\|y', t)
        self.assertNotIn('c\nd', t)

    def test_comments_without_prov_skipped(self):
        group = {'content_layer': 'notes', 'label': 'comment_section', 'children': [ref('texts', 1)]}
        d = doc([text('A', 1), text('[author: X]: c', layer='notes')], children=[ref('texts', 0), ref('groups', 0)],
                groups=[group])
        self.assertEqual(load_docling_pages()(d), [(0, 'A')])

    def test_xlsx_sheet_names(self):
        p = pages('book3_xlsx')
        for (_, t), name in zip(p, 'ABC'):
            self.assertTrue(t.startswith(f'Sheet: {name}'), t)

    def test_sheet_name_not_inherited_by_sibling(self):
        sheet = {'content_layer': 'body', 'label': 'sheet', 'name': 'A', 'children': [ref('texts', 0)]}
        d = doc([text('a', 1), text('X', 2)], children=[ref('groups', 0), ref('texts', 1)], groups=[sheet])
        self.assertEqual(load_docling_pages()(d), [(0, 'Sheet: A\n\na'), (1, 'X')])

    def test_no_prov_returns_empty(self):
        self.assertEqual(load_docling_pages()({'body': {'children': [{'$ref': '#/texts/0'}]},
                                               'texts': [{'text': 'x', 'content_layer': 'body'}]}), [])

    def test_furniture_skipped(self):
        d = doc([text('BODY', 1), text('HEADER', 1, layer='furniture')])
        self.assertEqual(load_docling_pages()(d), [(0, 'BODY')])

    def test_marker_in_both_patched_files(self):
        for rel in (LOADER, ROUTER):
            self.assertIn(MARKER, _src[rel].split('\n'), rel)  # exact line, column 0

    def test_merge_respects_page(self):
        ns = {'Document': Doc}
        exec(extract(ROUTER, 'can_merge_chunks'), ns)
        f = ns['can_merge_chunks']
        mk = lambda **m: SimpleNamespace(metadata={'source': 's', 'file_id': 'f', **m})
        self.assertFalse(f(mk(page=0), mk(page=1)))
        self.assertTrue(f(mk(page=0), mk(page=0)))
        self.assertTrue(f(mk(), mk()))

    def split(self, *items):
        return load_docling_pages()(doc([text('A', 1), *items]))

    def test_cross_page_split_two_pages(self):
        self.assertEqual(self.split(spans('abc def', (1, (0, 3)), (2, (4, 7)))), [(0, 'A\n\nabc'), (1, 'def')])

    def test_cross_page_split_three_pages(self):
        self.assertEqual(self.split(spans('aa bb cc', (1, (0, 2)), (2, (3, 5)), (3, (6, 8)))),
                         [(0, 'A\n\naa'), (1, 'bb'), (2, 'cc')])
        with self.subTest('page 1 twice'):
            self.assertEqual(self.split(spans('aa bb cc', (1, (0, 2)), (1, (3, 5)), (2, (6, 8)))),
                             [(0, 'A\n\naa\n\nbb'), (1, 'cc')])

    def test_cross_page_split_arabic(self):
        self.assertEqual(self.split(spans('مرحبا بالعالم', (1, (0, 5)), (2, (6, 13)))),
                         [(0, 'A\n\nمرحبا'), (1, 'بالعالم')])

    def test_cross_page_split_strips_parts(self):
        self.assertEqual(self.split(spans('  abc def ', (1, (0, 5)), (2, (5, 10)))), [(0, 'A\n\nabc'), (1, 'def')])

    def test_cross_page_invalid_stays_unpaged(self):
        bad = {'bool span': spans('abc def', (1, (False, 3)), (2, (4, 7))),
               'float span': spans('abc def', (1, (0.0, 3.0)), (2, (4, 7))),
               'page_no 0': spans('abc def', (0, (0, 3)), (2, (4, 7))),
               'page_no bool': spans('abc def', (True, (0, 3)), (2, (4, 7))),
               'page_no str': spans('abc def', ('2', (0, 3)), (3, (4, 7))),
               'page_no None': spans('abc def', (None, (0, 3)), (2, (4, 7))),
               'dropped hyphen out of bounds': spans('abcdef', (1, (0, 4)), (2, (5, 8))),
               'overlap': spans('abcd ef', (1, (0, 3)), (2, (4, 6)), (3, (5, 7))),
               'non-space gap, kept hyphen': spans('AB-cd ef', (1, (0, 3)), (2, (4, 6)), (3, (6, 8))),
               'bounds only': spans('abc def', (1, (0, 3)), (2, (4, 9))),
               'overlap only': spans('abc def', (1, (0, 5)), (2, (4, 7))),
               'non-space before first span': spans('xabc def', (1, (1, 4)), (2, (5, 8))),
               'out of prov order': spans('abc def', (2, (4, 7)), (1, (0, 3))),
               'list marker shape': spans('- abc', (1, (0, 1)), (2, (0, 5))),
               'stripped marker overlap': spans('abc def ghi', (1, (0, 9)), (2, (8, 11)))}
        missing = spans('abc def', (1, (0, 3)), (2, (4, 7)))
        del missing['prov'][1]['charspan']
        bad['missing charspan'] = missing
        for name, item in bad.items():
            with self.subTest(name):
                self.assertEqual(self.split(item), [(0, 'A'), (None, item['text'])])

    def test_cross_page_table_stays_unpaged(self):
        table = {'content_layer': 'body', 'label': 'table', 'children': [], 'data': {'grid': [[{'text': 'x'}]]},
                 'prov': [{'page_no': 1, 'charspan': [0, 0]}, {'page_no': 2, 'charspan': [0, 0]}]}
        d = doc([text('A', 1)], children=[ref('texts', 0), ref('tables', 0)], tables=[table])
        self.assertEqual(load_docling_pages()(d), [(0, 'A'), (None, '| x |\n|---|')])

    def test_cross_page_notes_not_split(self):
        n = spans('n1 n2', (1, (0, 2)), (2, (3, 5)))
        n['content_layer'] = 'notes'
        self.assertEqual(self.split(n), [(0, 'A'), (None, 'Notes: n1 n2')])

    def test_cross_page_text_none_no_crash(self):
        n = spans('x', (1, (0, 0)), (2, (0, 0)))
        n['text'] = None
        self.assertEqual(self.split(n), [(0, 'A')])

    def test_cross_page_fixture(self):
        want = fixture('cross3_pdf_pages')
        got = dict(load_docling_pages()(fixture('cross3_pdf')))
        self.assertIsNone(got.get(None))  # nothing left unpaged
        nxt = 1
        for key in sorted(want):
            toks = [int(n) for n in re.findall(r'w(\d{4})x', got[int(key) - 1])]
            self.assertEqual([f'w{toks[0]:04d}x', f'w{toks[-1]:04d}x'], want[key], key)
            self.assertEqual(toks, list(range(nxt, nxt + len(toks))), key)  # consecutive: no gap, no repeat
            nxt += len(toks)
        self.assertEqual(nxt - 1, int(want[max(want)][1][1:5]))  # total = number of the last token

    def test_no_body_returns_empty(self):
        self.assertEqual(load_docling_pages()({}), [])

    def test_loader_pages(self):
        docs = run_loader('md', fixture('deck5_pptx'), mime_type='application/x')
        self.assertEqual([d.metadata['page'] for d in docs], [0, 1, 2, 3, 4])
        self.assertEqual(docs[0].metadata['Content-Type'], 'application/x')
        docs = run_loader('md', doc([text('A', 1), text('B')]))
        self.assertEqual([d.metadata.get('page') for d in docs], [0, None])
        self.assertNotIn('page', docs[-1].metadata)
        docs = run_loader('the markdown', None)
        self.assertEqual(len(docs), 1)
        self.assertEqual(docs[0].page_content, 'the markdown')
        self.assertNotIn('page', docs[0].metadata)
        self.assertEqual(run_loader('', {})[0].page_content, '<No text content found>')
        docs = run_loader('md', doc([text('A', 1), spans('abc def', (1, (0, 3)), (2, (4, 7)))]))
        self.assertEqual([d.metadata['page'] for d in docs], [0, 1])


if __name__ == '__main__':
    unittest.main()
