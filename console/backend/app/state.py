"""Console-only state. The station remains usable without this database."""
import json
import secrets
import sqlite3
import threading
import time
from contextlib import contextmanager

from .schema import SCHEMA


class State:
    def __init__(self, path=":memory:"):
        self.lock = threading.Lock()
        self.db = sqlite3.connect(path, check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.executescript(SCHEMA + """
            CREATE TABLE IF NOT EXISTS membership (
                id INTEGER PRIMARY KEY AUTOINCREMENT, node TEXT UNIQUE NOT NULL, phase TEXT NOT NULL,
                ticket TEXT UNIQUE, credential TEXT UNIQUE, expires INTEGER, revision INTEGER DEFAULT 1,
                seen INTEGER, mode TEXT, listeners INTEGER, role TEXT NOT NULL DEFAULT 'edge'
            );
            CREATE TABLE IF NOT EXISTS removed_nodes (node TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS membership_events (
                id INTEGER PRIMARY KEY, node TEXT, action TEXT, actor TEXT, at INTEGER
            );
            CREATE TABLE IF NOT EXISTS program (id INTEGER PRIMARY KEY, data TEXT);
            CREATE TABLE IF NOT EXISTS titles (id INTEGER PRIMARY KEY, name TEXT, title TEXT, at INTEGER);
            CREATE TABLE IF NOT EXISTS revoked (id TEXT PRIMARY KEY, expires INTEGER);
            CREATE TABLE IF NOT EXISTS account_sessions (
                username TEXT PRIMARY KEY, fingerprint BLOB NOT NULL, generation TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS codes (actor TEXT PRIMARY KEY, step INTEGER);
            CREATE TABLE IF NOT EXISTS changes (
                id INTEGER PRIMARY KEY, at INTEGER, actor TEXT, operation TEXT, status INTEGER
            );
            CREATE TABLE IF NOT EXISTS samples (
                at INTEGER PRIMARY KEY, node TEXT, listeners INTEGER, mounts TEXT
            );
        """)

        if "role" not in {r["name"] for r in self.db.execute("PRAGMA table_info(membership)")}:
            self.db.execute("ALTER TABLE membership ADD COLUMN role TEXT NOT NULL DEFAULT 'edge'")

    @contextmanager
    def transaction(self):
        with self.lock, self.db:
            yield self.db

    def account_generations(self, fingerprints):
        """Keep unchanged logins across restart. Never reissue a prior generation on reversion."""
        with self.transaction() as db:
            existing = {r["username"] for r in db.execute("SELECT username FROM account_sessions")}
            db.executemany("DELETE FROM account_sessions WHERE username=?",
                           ((name,) for name in existing - fingerprints.keys()))
            db.executemany("""INSERT INTO account_sessions VALUES (?, ?, ?)
                ON CONFLICT(username) DO UPDATE SET
                    generation=excluded.generation, fingerprint=excluded.fingerprint
                WHERE account_sessions.fingerprint != excluded.fingerprint""",
                           ((name, fingerprint, secrets.token_urlsafe(24))
                            for name, fingerprint in fingerprints.items()))
            return {r["username"]: r["generation"] for r in db.execute(
                "SELECT username,generation FROM account_sessions")}

    def revoke(self, sid, age):
        with self.transaction() as db:
            db.execute("DELETE FROM revoked WHERE expires < ?", (time.time(),))
            db.execute("INSERT OR REPLACE INTO revoked VALUES (?, ?)", (sid, time.time() + age + 1))

    def revoked(self, sid):
        with self.transaction() as db:
            return db.execute("SELECT 1 FROM revoked WHERE id=?", (sid,)).fetchone() is not None

    def consume(self, actor, step):
        with self.transaction() as db:
            return db.execute("""INSERT INTO codes VALUES (?, ?) ON CONFLICT(actor)
                DO UPDATE SET step=excluded.step WHERE step < excluded.step""", (actor, step)).rowcount == 1

    def record(self, actor, operation, status):
        with self.transaction() as db:
            db.execute("INSERT INTO changes(at,actor,operation,status) VALUES (?,?,?,?)",
                       (int(time.time()), actor, operation, status))
            db.execute("DELETE FROM changes WHERE id <= (SELECT max(id)-10000 FROM changes)")

    def changes(self):
        with self.transaction() as db:
            return [dict(r) for r in db.execute("SELECT * FROM changes ORDER BY id DESC LIMIT 100")]

    def sample(self, snapshot, at):
        mounts = snapshot.get("mounts", [])
        counts = [m.get("listeners") for m in mounts]
        total = sum(counts) if snapshot.get("node") and None not in counts else None
        with self.transaction() as db:
            db.execute("INSERT OR REPLACE INTO samples VALUES (?,?,?,?)",
                       (at, snapshot.get("node"), total, json.dumps(mounts)))
            db.execute("DELETE FROM samples WHERE at < ?", (at - 86400,))

    def history(self):
        with self.transaction() as db:
            return [dict(r) for r in db.execute(
                "SELECT at,node,listeners FROM samples WHERE at >= ? ORDER BY at DESC LIMIT 2880",
                (time.time() - 86400,))]

    def schedule(self):
        with self.transaction() as db:
            row = db.execute("SELECT data FROM program WHERE id=1").fetchone()
            return json.loads(row[0]) if row else None

    def save(self, value):
        with self.transaction() as db:
            db.execute("INSERT OR REPLACE INTO program VALUES(1,?)", (json.dumps(value),))

    def title(self, name, title, at):
        with self.transaction() as db:
            last = db.execute("SELECT title FROM titles WHERE name=? ORDER BY id DESC LIMIT 1",
                              (name,)).fetchone()
            if not last or last[0] != title:
                db.execute("INSERT INTO titles(name,title,at) VALUES (?,?,?)", (name, title, at))
                db.execute("DELETE FROM titles WHERE id <= (SELECT max(id)-500 FROM titles)")

    def recent(self, name):
        with self.transaction() as db:
            return [dict(r) for r in db.execute(
                "SELECT title,at FROM titles WHERE name=? AND at>=? ORDER BY id DESC LIMIT 12",
                (name, time.time()-86400))]
