"""Tests for purge.py + unused-files.sql. Run: openwebui/.venv/bin/python -I tests/test_purge.py -v
Everything happens in temp dirs with made-up data; the real install is never touched."""
import contextlib
import json
import os
import re
import secrets
import shutil
import sqlite3
import subprocess
import tempfile
import time
import unittest
import uuid

import chromadb
from chromadb import Settings

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PY = os.path.join(REPO, 'openwebui', '.venv', 'bin', 'python')
SECRET = 'SECRETNAME'

# The spec's "Keep-rule text scan" -- one list; unused-files.sql is checked against it below.
SCAN = {
    'chat': ['chat', 'meta'],
    'chat_message': ['content', 'output', 'files', 'sources', 'embeds', 'meta', 'data'],
    'note': ['data', 'meta'],
    'folder': ['items', 'meta', 'data'],
    'message': ['content', 'data', 'meta'],
    'model': ['params', 'meta'],
    'knowledge': ['data', 'meta'],
    'user': ['profile_image_url', 'profile_banner_image_url', 'info', 'settings'],
    'config': ['value'],
    'prompt': ['content', 'data', 'meta'],
    'skill': ['content', 'data', 'meta'],
    'memory': ['content', 'meta'],
    'shared_chat': ['chat'],
    'model_history': ['snapshot'],
    'prompt_history': ['snapshot'],
    'skill_history': ['snapshot'],
    'tool_history': ['snapshot'],
    'function_history': ['snapshot'],
    'tool': ['content', 'specs', 'meta', 'valves'],
    'function': ['content', 'meta', 'valves'],
}
# NOT NULL columns (no default) per table, so a row can be inserted with just the column under test.
NOT_NULL = {
    'chat': {'meta': '{}'},
    'chat_message': {'chat_id': 'c', 'role': 'user'},
    'folder': {'user_id': 'u', 'name': 'n', 'is_expanded': 0, 'created_at': 0, 'updated_at': 0},
    'knowledge': {'user_id': 'u', 'name': 'n', 'created_at': 0},
    'prompt': {'user_id': 'u', 'name': 'n', 'content': '', 'is_active': 1, 'created_at': 0, 'updated_at': 0},
    'skill': {'user_id': 'u', 'name': 'n', 'content': '', 'is_active': 1, 'created_at': 0, 'updated_at': 0},
    'shared_chat': {'chat_id': 'c', 'user_id': 'u'},
    'model_history': {'model_id': 'm', 'snapshot': '{}', 'user_id': 'u', 'created_at': 0},
    'prompt_history': {'prompt_id': 'p', 'snapshot': '{}', 'user_id': 'u', 'created_at': 0},
    'skill_history': {'skill_id': 's', 'snapshot': '{}', 'user_id': 'u', 'created_at': 0},
    'tool_history': {'tool_id': 't', 'snapshot': '{}', 'user_id': 'u', 'created_at': 0},
    'function_history': {'function_id': 'f', 'snapshot': '{}', 'user_id': 'u', 'created_at': 0},
}

GUARD = """
import sys, runpy, importlib.abc
class Guard(importlib.abc.MetaPathFinder):
    def find_spec(self, name, path, target=None):
        if name.startswith('open_webui'):
            open(sys.argv[1], 'w').close()
            raise ImportError('open_webui import attempted')
sys.meta_path.insert(0, Guard())
runpy.run_path('purge.py', run_name='__main__')
"""
TS = r'\d{4}-\d\d-\d\d \d\d:\d\d:\d\d'


def base_env(tmp, data):
    return {'HOME': tmp, 'PATH': '/usr/bin:/bin', 'DATA_DIR': data, 'FROM_INIT_PY': 'true',
            'WEBUI_SECRET_KEY': 'test', 'ANONYMIZED_TELEMETRY': 'False', 'OFFLINE_MODE': 'True',
            'STATIC_DIR': os.path.join(tmp, 'static')}


def read(path, mode='r'):
    with open(path, mode) as f:
        return f.read()


def write(path, text):
    with open(path, 'w') as f:
        f.write(text)


def raw(path):
    out = b''
    for p in (path, path + '-wal'):
        if os.path.exists(p):
            out += read(p, 'rb')
    return out


class PurgeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tpl = os.path.realpath(tempfile.mkdtemp(prefix='purge-tpl-'))
        cls.addClassCleanup(shutil.rmtree, cls.tpl, True)
        subprocess.run([PY, '-I', '-c', 'import open_webui.models.files, open_webui.storage.provider, '
                        'open_webui.retrieval.vector.factory'],
                       env=base_env(cls.tpl, os.path.join(cls.tpl, 'data')), check=True,
                       capture_output=True, timeout=120)
        con = sqlite3.connect(os.path.join(cls.tpl, 'data', 'webui.db'))
        con.execute('pragma journal_mode=wal')
        con.close()

    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix='purge-test-'))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.data = os.path.join(self.tmp, 'data')
        shutil.copytree(os.path.join(self.tpl, 'data'), self.data)
        for f in ('purge.py', 'unused-files.sql'):
            shutil.copy(os.path.join(REPO, f), self.tmp)
        self.web = os.path.join(self.data, 'webui.db')
        self.vdir = os.path.join(self.data, 'vector_db')
        self.cdb = os.path.join(self.vdir, 'chroma.sqlite3')
        self.uploads = os.path.join(self.data, 'uploads')

    # ---- fixture helpers ----
    def q(self, path, sql, args=()):
        con = sqlite3.connect(path)
        try:
            rows = con.execute(sql, args).fetchall()
            con.commit()
            return rows
        finally:
            con.close()

    def ins(self, table, **cols):
        row = {**NOT_NULL.get(table, {}), **cols}
        if 'name' in row and table in ('skill', 'prompt', 'folder', 'knowledge'):
            row['name'] = cols.get('name', str(uuid.uuid4()))
        if table != 'config':
            row.setdefault('id', str(uuid.uuid4()))
        self.q(self.web, f'insert into "{table}" ({",".join(row)}) values ({",".join("?" * len(row))})',
               list(row.values()))
        return row.get('id')

    def add_file(self, fid, name=SECRET + '.pdf', text='text', path=None, meta=None):
        path = path or os.path.join(self.uploads, f'{fid}_{name}')
        m = {'name': name, 'size': len(text), **(meta or {})}
        self.q(self.web, 'insert into file (id, filename, meta, data, path, created_at, updated_at) '
               'values (?,?,?,?,?,0,0)', (fid, name, json.dumps(m), json.dumps({'content': text}), path))
        write(path, text)
        return path

    @contextlib.contextmanager
    def chroma(self):
        c = chromadb.PersistentClient(path=self.vdir, settings=Settings(anonymized_telemetry=False))
        try:
            yield c
        finally:
            c.close()

    @contextlib.contextmanager
    def idle_reader(self):
        """An idle reader (no open transaction) on webui.db: without it purge's own connection is the last
        one open and its close checkpoints, hiding a wrong VACUUM/checkpoint order."""
        h = sqlite3.connect(self.web)
        h.execute('select count(*) from file').fetchall()
        try:
            yield
        finally:
            h.close()

    def add_collection(self, name, text='text'):
        with self.chroma() as c:
            c.create_collection(name, embedding_function=None).add(
                ids=['1'], embeddings=[[0.1, 0.2, 0.3]], documents=[text], metadatas=[{'file_id': name}])

    def add_index(self, fid, text='text'):
        self.add_collection(f'file-{fid}', text)

    def has_collection(self, name):
        return self.q(self.cdb, 'select count(*) from collections where name=?', (name,))[0][0] == 1

    def vec_dirs(self, name):
        return [os.path.join(self.vdir, r[0]) for r in self.q(
            self.cdb, "select s.id from segments s join collections c on c.id=s.collection "
            "where c.name=? and s.scope='VECTOR'", (name,))]

    def live_file(self, fid, text='text'):
        """A kept file: row + upload + index + a live chat_file link."""
        self.add_file(fid, text=text)
        self.add_index(fid, text)
        chat = self.ins('chat')
        self.ins('chat_file', user_id='u', chat_id=chat, file_id=fid, created_at=0, updated_at=0)

    def has_row(self, fid):
        return self.q(self.web, 'select count(*) from file where id=?', (fid,))[0][0] == 1

    def upload(self, fid):
        return os.path.join(self.uploads, f'{fid}_{SECRET}.pdf')

    def run_purge(self, guard_imports=False, timeout=120, **env):
        e = {**base_env(self.tmp, self.data), **env}
        cmd = ([PY, '-I', '-c', GUARD, os.path.join(self.tmp, 'imported')] if guard_imports
               else [PY, '-I', 'purge.py'])
        p = subprocess.run(cmd, cwd=self.tmp, env=e, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr

    def log_lines(self):
        p = os.path.join(self.tmp, 'logs', 'purge.log')
        return read(p).splitlines() if os.path.exists(p) else []

    def edit_purge(self, old, new):
        p = os.path.join(self.tmp, 'purge.py')
        s = read(p)
        self.assertIn(old, s)
        write(p, s.replace(old, new))

    def fts(self):
        return self.q(self.cdb, 'select count(*), coalesce(sum(length(block)),0) from embedding_fulltext_search_data')[0]

    # ---- tests ----
    def test_sql_scans_exactly_the_spec_list(self):
        sql = read(os.path.join(REPO, 'unused-files.sql'))
        self.assertTrue(sql.startswith('-- ponytail:'))
        self.assertFalse(sql.rstrip().endswith(';'))
        self.assertFalse(sql.rstrip().splitlines()[-1].lstrip().startswith('--'))
        found = {}
        for t, c in re.findall(r'instr\(coalesce\("(\w+)"\."(\w+)"', sql):
            found.setdefault(t, []).append(c)
        self.assertEqual({t: sorted(c) for t, c in found.items()}, {t: sorted(c) for t, c in SCAN.items()})
        self.assertNotIn('feedback', sql)

    def test_removes_file_of_deleted_chat(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.add_index(fid)
        self.ins('chat_file', user_id='u', chat_id='gone', file_id=fid, created_at=0, updated_at=0)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, 'purge: removed 1 files (0.0 MB), 1 search indexes\n'), err)
        self.assertFalse(self.has_row(fid))
        self.assertFalse(os.path.exists(self.upload(fid)))
        self.assertFalse(self.has_collection(f'file-{fid}'))
        self.assertEqual(self.q(self.web, 'select count(*) from chat_file')[0][0], 0)

    def test_keeps_every_reference_kind(self):
        kept = {}  # file id -> what keeps it
        for table, cols in SCAN.items():
            for col in cols:
                fid = str(uuid.uuid4())
                kept[fid] = f'{table}.{col}'
                value = f'{{"x": "{fid}"}}'
                if (table, col) == ('chat_message', 'files'):
                    value = json.dumps([{'id': fid, 'type': 'file'}])
                elif col in ('profile_image_url', 'profile_banner_image_url'):
                    value = f'/api/v1/files/{fid}/content'
                elif col == 'content':
                    value = f'see file {fid} here'
                extra = {'key': f'k{fid}'} if table == 'config' else {}
                self.ins(table, **extra, **{col: value})
        live = {'chat': self.ins('chat'), 'knowledge': self.ins('knowledge'), 'channel': self.ins('channel')}
        links = {'chat_file': ('chat_id', live['chat']), 'knowledge_file': ('knowledge_id', live['knowledge']),
                 'channel_file': ('channel_id', live['channel'])}
        for table, (col, parent) in links.items():
            fid = str(uuid.uuid4())
            kept[fid] = table
            self.ins(table, user_id='u', file_id=fid, created_at=0, updated_at=0, **{col: parent})
        unused = str(uuid.uuid4())
        for fid in [*kept, unused]:
            self.add_file(fid)
            self.add_index(fid)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, 'purge: removed 1 files (0.0 MB), 1 search indexes\n'), err)
        lost = [why for fid, why in kept.items() if not (
            self.has_row(fid) and os.path.exists(self.upload(fid)) and self.has_collection(f'file-{fid}')
            and self.vec_dirs(f'file-{fid}') and all(os.path.isdir(d) for d in self.vec_dirs(f'file-{fid}')))]
        self.assertEqual(lost, [])
        self.assertFalse(self.has_row(unused))
        self.assertFalse(os.path.exists(self.upload(unused)))

    def test_feedback_does_not_keep(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.ins('feedback', snapshot=json.dumps({'x': fid}), created_at=0, updated_at=0)
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 0, err)
        self.assertFalse(self.has_row(fid))

    def test_sweeps_orphans(self):
        keeper = str(uuid.uuid4())
        self.live_file(keeper)  # proves the vector layout
        orphan_up = os.path.join(self.uploads, f'{uuid.uuid4()}_{SECRET}.pdf')
        notes = os.path.join(self.uploads, 'notes.txt')
        for p in (orphan_up, notes):
            write(p, 'x')
        orphan_coll = str(uuid.uuid4())
        self.add_index(orphan_coll)
        orphan_dir = os.path.join(self.vdir, str(uuid.uuid4()))
        keepme = os.path.join(self.vdir, 'keepme')
        os.mkdir(orphan_dir)
        os.mkdir(keepme)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, 'purge: removed 1 files (0.0 MB), 1 search indexes\n'), err)
        self.assertFalse(os.path.exists(orphan_up))
        self.assertFalse(self.has_collection(f'file-{orphan_coll}'))
        self.assertFalse(os.path.exists(orphan_dir))
        self.assertTrue(os.path.exists(notes))
        self.assertTrue(os.path.isdir(keepme))
        self.assertTrue(self.has_row(keeper))

    def test_no_filename_anywhere(self):
        a, b = str(uuid.uuid4()), str(uuid.uuid4())
        for fid in (a, b):
            self.add_file(fid)
            self.add_index(fid)
        os.remove(self.upload(b))  # forces Storage.delete_file's "not found" warning
        with self.idle_reader():
            rc, out, err = self.run_purge()
            self.assertEqual(rc, 0, err)
            log = '\n'.join(self.log_lines())
            for text in (out, err, log):
                self.assertNotIn(SECRET, text)
            for fid in (a, b):
                self.assertRegex(log, f'{TS} removed file {fid}')
            hits = [os.path.join(d, f) for d, _, fs in os.walk(self.tmp) for f in fs
                    if SECRET.encode() in raw(os.path.join(d, f))]
        self.assertEqual(hits, [])

    def test_deleted_text_gone_from_disk(self):
        marker = f'MARKER-{uuid.uuid4()}'
        gone, kept = str(uuid.uuid4()), str(uuid.uuid4())
        self.add_file(gone, text=marker)
        self.add_index(gone, secrets.token_hex(10240) + marker)
        self.live_file(kept, 'short')
        self.assertIn(marker.encode(), raw(self.web))
        self.assertIn(marker.encode(), raw(self.cdb))
        with self.idle_reader():
            rc, out, err = self.run_purge()
            self.assertEqual(rc, 0, err)
            self.assertFalse(self.has_row(gone))
            self.assertNotIn(marker.encode(), raw(self.web))
            self.assertNotIn(marker.encode(), raw(self.cdb))
        before = self.fts()
        self.q(self.cdb, "INSERT INTO embedding_fulltext_search(embedding_fulltext_search) VALUES('optimize')")
        self.assertEqual(self.fts(), before)
        self.assertLess(before[1], 4096)

    def test_live_vector_dirs_survive(self):
        kid = self.ins('knowledge')
        self.add_collection(kid)
        keep = str(uuid.uuid4())
        self.live_file(keep)
        gone = str(uuid.uuid4())
        self.add_file(gone)
        self.add_index(gone)
        orphan = os.path.join(self.vdir, str(uuid.uuid4()))
        os.mkdir(orphan)
        dirs = self.vec_dirs(kid) + self.vec_dirs(f'file-{keep}')
        self.assertEqual(len(dirs), 2)
        self.assertTrue(all(os.path.isdir(d) for d in dirs))
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 0, err)
        self.assertTrue(all(os.path.isdir(d) for d in dirs))
        self.assertFalse(os.path.exists(orphan))
        self.assertFalse(self.has_collection(f'file-{gone}'))

    def test_no_layout_proof_keeps_dirs(self):
        orphan = os.path.join(self.vdir, str(uuid.uuid4()))
        os.mkdir(orphan)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, ''), err)
        self.assertTrue(os.path.isdir(orphan))

    def test_collection_named_dir_kept(self):
        kid = self.ins('knowledge')
        self.add_collection(kid)
        cid = self.q(self.cdb, 'select id from collections where name=?', (kid,))[0][0]
        d = os.path.join(self.vdir, cid)
        os.mkdir(d)
        self.assertEqual(len(self.vec_dirs(kid)), 1)
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 0, err)
        self.assertTrue(os.path.isdir(d))
        self.assertTrue(os.path.isdir(self.vec_dirs(kid)[0]))

    def test_last_collection_deleted(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.add_index(fid)
        own = self.vec_dirs(f'file-{fid}')[0]
        orphan = os.path.join(self.vdir, str(uuid.uuid4()))
        os.mkdir(orphan)
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 0, err)
        self.assertFalse(self.has_collection(f'file-{fid}'))
        self.assertFalse(os.path.exists(own))
        self.assertFalse(os.path.exists(orphan))

    def test_deleted_chat_text_gone(self):
        marker = f'MARKER-{uuid.uuid4()}'
        chat = self.ins('chat', chat=json.dumps({'t': marker}))
        msg = self.ins('chat_message', chat_id=chat, content=json.dumps(marker))
        self.assertIn(marker.encode(), raw(self.web))
        self.q(self.web, 'delete from chat where id=?', (chat,))
        self.q(self.web, 'delete from chat_message where id=?', (msg,))
        with self.idle_reader():
            rc, out, err = self.run_purge()
            self.assertEqual((rc, out), (0, ''), err)
            self.assertNotIn(marker.encode(), raw(self.web))

    def test_one_bad_file_does_not_block_others(self):
        bad, good = str(uuid.uuid4()), str(uuid.uuid4())
        for fid in (bad, good):
            self.add_file(fid)
            self.add_index(fid)
        os.remove(self.upload(bad))
        os.mkdir(self.upload(bad))
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 1, err)
        self.assertTrue(self.has_row(bad))
        self.assertTrue(os.path.isdir(self.upload(bad)))
        self.assertFalse(self.has_row(good))
        self.assertFalse(os.path.exists(self.upload(good)))
        log = self.log_lines()
        self.assertTrue(any(re.fullmatch(f'{TS} ERROR delete {bad}: \\w+', l) for l in log), log)
        self.assertTrue(any(l.endswith(' compacted') for l in log), log)
        self.assertTrue(out.startswith('purge: removed 1 files'), out)

    def test_failure_paths_leak_no_filename(self):
        for how in ('directory', 'chmod'):
            fid = str(uuid.uuid4())
            self.add_file(fid)
            if how == 'directory':
                os.remove(self.upload(fid))
                os.mkdir(self.upload(fid))
                rc, out, err = self.run_purge()
            else:
                os.chmod(self.uploads, 0o500)
                try:
                    rc, out, err = self.run_purge()
                finally:
                    os.chmod(self.uploads, 0o700)
            self.assertEqual(rc, 1, (how, err))
            log = '\n'.join(self.log_lines())
            self.assertRegex(log, f'ERROR delete {fid}: ' + ('PermissionError' if how == 'chmod' else r'\w+'))
            for text in (out, err, log):
                self.assertNotIn(SECRET, text)
            self.assertTrue(self.has_row(fid))

    def test_shared_upload_kept(self):
        unused, kept = str(uuid.uuid4()), str(uuid.uuid4())
        shared = self.add_file(unused)
        self.add_file(kept, path=shared)
        chat = self.ins('chat')
        self.ins('chat_file', user_id='u', chat_id=chat, file_id=kept, created_at=0, updated_at=0)
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 0, err)
        self.assertFalse(self.has_row(unused))
        self.assertTrue(self.has_row(kept))
        self.assertTrue(os.path.isfile(shared))

    def test_compaction_failure_reported(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.add_index(fid)
        r = sqlite3.connect(self.web, isolation_level=None)
        try:
            r.execute('BEGIN')
            r.execute('select count(*) from file').fetchall()
            rc, out, err = self.run_purge()
        finally:
            r.execute('COMMIT')
            r.close()
        self.assertEqual(rc, 1, err)
        self.assertTrue(any(re.fullmatch(f'{TS} ERROR compact: \\w+', l) for l in self.log_lines()))
        self.assertFalse(self.has_row(fid))
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, ''), err)
        self.assertTrue(self.log_lines()[-1].endswith(' compacted'))

    def _refused(self, last, guard=True, **env):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        rc, out, err = self.run_purge(guard_imports=guard, **env)
        self.assertEqual(rc, 1, err)
        self.assertTrue(self.has_row(fid))
        self.assertTrue(os.path.exists(self.upload(fid)))
        self.assertRegex(self.log_lines()[-1], f'^{TS} ERROR setup: {last}$')
        self.assertFalse(os.path.exists(os.path.join(self.tmp, 'imported')))

    def test_refuses_other_backends(self):
        for env in ({'VECTOR_DB': 'qdrant'}, {'STORAGE_PROVIDER': 's3'}, {'CHROMA_HTTP_HOST': '127.0.0.1'},
                    {'USE_SLIM_DOCKER': 'true'}):
            with self.subTest(env):
                self._refused('backend', **env)

    def test_refuses_other_database(self):
        self._refused('backend', guard=False, DATABASE_URL=f'sqlite:///{self.tmp}/other.db')

    def test_refuses_other_version(self):
        self.edit_purge("OPENWEBUI_VERSION = '0.13.5'", "OPENWEBUI_VERSION = '0.0.0'")
        self._refused('version')

    def test_pending_knowledge_upload_kept(self):
        kid = self.ins('knowledge')
        fid = str(uuid.uuid4())
        self.add_file(fid, meta={'data': {'knowledge_id': kid}})
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, ''), err)
        self.assertTrue(self.has_row(fid))
        self.assertTrue(os.path.exists(self.upload(fid)))

    def test_timeout_does_not_hang(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.edit_purge('PURGE_TIMEOUT = 120', 'PURGE_TIMEOUT = 5')
        lock = sqlite3.connect(self.cdb, isolation_level=None)
        try:
            lock.execute('BEGIN EXCLUSIVE')
            t = time.time()
            rc, out, err = self.run_purge(timeout=30)
            self.assertLess(time.time() - t, 30)
        finally:
            lock.close()
        self.assertNotEqual(rc, 0)
        self.assertTrue(self.has_row(fid))
        self.assertTrue(os.path.exists(self.upload(fid)))
        self.assertTrue(self.log_lines()[-1].endswith(' started'), self.log_lines())

    def test_no_db_is_silent(self):
        os.remove(self.web)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, ''), err)
        self.assertFalse(os.path.exists(self.web))

    def test_compacts_with_nothing_to_delete(self):
        name = f'other-{uuid.uuid4()}'
        self.add_collection(name, secrets.token_hex(10240))
        with self.chroma() as c:
            c.delete_collection(name)
        self.assertGreaterEqual(self.fts()[1], 20000)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, ''), err)
        self.assertLess(self.fts()[1], 4096)

    def test_second_run_is_silent(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.assertEqual(self.run_purge()[0], 0)
        rc, out, err = self.run_purge()
        self.assertEqual((rc, out), (0, ''), err)
        self.assertEqual(sum(l.endswith(' compacted') for l in self.log_lines()), 2)

    def test_error_exits_1_and_deletes_nothing(self):
        fid = str(uuid.uuid4())
        self.add_file(fid)
        self.add_index(fid)
        write(os.path.join(self.tmp, 'unused-files.sql'), 'select nope from file')
        rc, out, err = self.run_purge()
        self.assertEqual(rc, 1, err)
        self.assertTrue(self.has_row(fid))
        self.assertTrue(os.path.exists(self.upload(fid)))
        self.assertTrue(self.has_collection(f'file-{fid}'))
        self.assertTrue(any(' ERROR ' in l for l in self.log_lines()))


if __name__ == '__main__':
    unittest.main()
