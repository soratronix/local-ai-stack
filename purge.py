"""Delete uploaded files nothing references (see docs/design/02b-file-cleanup.md).
Run as `<venv>/python -I purge.py` from $STACK_HOME with Open WebUI's clean env + .env + FROM_INIT_PY=true,
only while Open WebUI is stopped. Exit 0 = ok, 1 = an error was logged. Logs ids, uuid prefixes, steps and
exception class names only -- never a filename."""
import asyncio
import datetime
import importlib.metadata
import os
import re
import shutil
import signal
import sqlite3
import sys

PURGE_TIMEOUT = 120
OPENWEBUI_VERSION = '0.13.5'
HERE = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(HERE, 'logs', 'purge.log')
UUID = re.compile(r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
LINKS = (('chat_file', 'chat_id', 'chat'), ('knowledge_file', 'knowledge_id', 'knowledge'),
         ('channel_file', 'channel_id', 'channel'))
errors = 0
n_files = n_idx = n_bytes = 0


def log(msg):
    with open(LOG, 'a') as f:
        f.write(f'{datetime.datetime.now():%Y-%m-%d %H:%M:%S} {msg}\n')


def fail(step, exc):
    global errors
    errors += 1
    log(f'ERROR {step}: {type(exc).__name__}')


def refuse(why):
    global errors
    errors += 1
    log(f'ERROR setup: {why}')
    return 1


def query(path, sql):
    con = sqlite3.connect(path)
    try:
        return con.execute(sql).fetchall()
    finally:
        con.close()


def compact(path, fts=False):
    ok, con = True, None
    try:
        con = sqlite3.connect(path, isolation_level=None)
        con.execute('PRAGMA temp_store=MEMORY')
        try:
            if fts and con.execute("select 1 from sqlite_master where name='embedding_fulltext_search'").fetchone():
                con.execute("INSERT INTO embedding_fulltext_search(embedding_fulltext_search) VALUES('optimize')")
            con.execute('VACUUM')
        except Exception as e:
            ok = False
            fail('compact', e)
        if con.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchone()[0]:
            raise sqlite3.OperationalError('checkpoint busy')
    except Exception as e:
        ok = False
        fail('compact', e)
    finally:
        if con:
            con.close()
    return ok


def drop_dangling_links(web):
    con = sqlite3.connect(web)
    try:
        k = sum(con.execute(f'delete from {t} where {col} not in (select id from {parent}) '
                            f'or file_id not in (select id from file)').rowcount for t, col, parent in LINKS)
        con.commit()
        if k:
            log(f'removed {k} dangling link rows')
    except Exception as e:
        fail('links', e)
    finally:
        con.close()


def sweep_uploads(web, upload_dir):
    global n_files, n_bytes
    try:
        rows = query(web, 'select id, path from file')
        ids = {r[0] for r in rows}
        bases = {os.path.basename(r[1]) for r in rows if r[1]}
        entries = list(os.scandir(upload_dir))
    except Exception as e:
        return fail('sweep', e)
    for e in entries:
        m = UUID.match(e.name)
        if not m or m.group() in ids or e.name in bases or not e.is_file(follow_symlinks=False):
            continue
        try:
            size = e.stat().st_size
            os.remove(e.path)
            n_files += 1
            n_bytes += size
            log(f'removed orphan upload {m.group()}')
        except Exception as x:
            fail('sweep', x)


def sweep_collections(web, cdb, client):
    global n_idx
    try:
        ids = {r[0] for r in query(web, 'select id from file')}
        names = [r[0] for r in query(cdb, 'select name from collections') if r[0].startswith('file-')]
    except Exception as e:
        return fail('sweep', e)
    for name in names:
        if name[5:] in ids:
            continue
        try:
            client.delete_collection(name)
            n_idx += 1
            log(f'removed search index {name}')
        except Exception as e:
            fail('sweep', e)


def sweep_vector_dirs(cdb, vdir):
    try:
        known = {r[0] for r in query(cdb, 'select id from segments union select id from collections')}
        entries = list(os.scandir(vdir))
    except Exception as e:
        return fail('sweep', e)
    for e in entries:
        if UUID.fullmatch(e.name) and e.name not in known and e.is_dir(follow_symlinks=False):
            try:
                shutil.rmtree(e.path)
                log(f'removed vector dir {e.name}')
            except Exception as x:
                fail('sweep', x)


def main():
    # ponytail: SIGALRM default kill only fires on an already-hung run; it could in theory land mid-write of a
    # Chroma index file -- accepted, purge never writes live collections.
    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    log('started')
    signal.alarm(PURGE_TIMEOUT)

    data = os.environ.get('DATA_DIR', '')
    if not data:
        return refuse('data_dir')
    web = os.path.join(data, 'webui.db')
    if not os.path.exists(web):
        return 0
    if importlib.metadata.version('open-webui') != OPENWEBUI_VERSION:
        return refuse('version')
    env = os.environ.get
    if (env('VECTOR_DB', 'chroma') != 'chroma' or env('STORAGE_PROVIDER', 'local') != 'local'
            or env('CHROMA_HTTP_HOST', '') or env('USE_SLIM_DOCKER', 'false').lower() == 'true'):
        return refuse('backend')

    out = os.dup(1)
    null = os.open(os.devnull, os.O_RDWR)
    os.dup2(null, 1)
    os.dup2(null, 2)

    try:
        from open_webui.config import CHROMA_DATA_PATH, STORAGE_PROVIDER, UPLOAD_DIR, VECTOR_DB
        from open_webui.env import DATA_DIR, DATABASE_URL
        from open_webui.internal import db as owdb
        from open_webui.models.files import Files
        from open_webui.retrieval.vector.factory import VECTOR_DB_CLIENT as client
        from open_webui.storage.provider import Storage
        # env.py loads a .env itself, so the post-import values can differ from os.environ
        if (VECTOR_DB != 'chroma' or STORAGE_PROVIDER != 'local'
                or DATABASE_URL != f'sqlite:///{DATA_DIR}/webui.db'):
            return refuse('backend')
        upload_dir, vdir = str(UPLOAD_DIR), str(CHROMA_DATA_PATH)
        cdb = os.path.join(vdir, 'chroma.sqlite3')
        paths = dict(query(web, 'select id, path from file'))
        unused = [r[0] for r in query(web, open(os.path.join(HERE, 'unused-files.sql')).read())]
        gone = set(unused)
        kept_bases = {os.path.basename(p) for i, p in paths.items() if p and i not in gone}
        layout_ok = any(os.path.isdir(os.path.join(vdir, r[0]))
                        for r in query(cdb, "select id from segments where scope='VECTOR'"))
    except Exception as e:
        fail('setup', e)
        return 1

    async def work():
        global n_files, n_idx, n_bytes
        for fid in unused:
            try:
                name = f'file-{fid}'
                if client.has_collection(name):
                    client.delete_collection(name)
                    n_idx += 1
                    log(f'removed search index {name}')
                path, size = paths[fid], 0
                if path and os.path.basename(path) not in kept_bases:
                    up = os.path.join(upload_dir, os.path.basename(path))
                    if os.path.lexists(up):
                        if not os.path.isfile(up):
                            raise OSError('not a regular file')
                        size = os.path.getsize(up)
                    Storage.delete_file(path)
                    n_bytes += size
                if not await Files.delete_file_by_id(fid):
                    raise RuntimeError('row delete failed')
                n_files += 1
                log(f'removed file {fid}')
            except Exception as e:
                fail(f'delete {fid}', e)
        drop_dangling_links(web)
        sweep_uploads(web, upload_dir)
        sweep_collections(web, cdb, client)
        if layout_ok:
            sweep_vector_dirs(cdb, vdir)
        try:  # release everything so VACUUM can run
            await owdb.async_engine.dispose()
            owdb.engine.dispose()
            client.client.close()
        except Exception as e:
            fail('release', e)

    try:
        asyncio.run(work())
    except Exception as e:
        fail('work', e)
    ok_web = compact(web)
    ok_chroma = compact(cdb, fts=True)
    if ok_web and ok_chroma:
        log('compacted')
    if n_files + n_idx:
        os.write(out, f'purge: removed {n_files} files ({n_bytes / 1048576:.1f} MB), {n_idx} search indexes\n'.encode())
    return 1 if errors else 0


if __name__ == '__main__':
    try:
        rc = main()
    except Exception as e:
        fail('unexpected', e)
        rc = 1
    sys.exit(rc)
