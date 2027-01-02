SCHEMA = """
CREATE TABLE IF NOT EXISTS agent_updates (
    member_id INTEGER PRIMARY KEY, revision INTEGER NOT NULL, job TEXT NOT NULL UNIQUE,
    action TEXT NOT NULL, current TEXT NOT NULL, target TEXT NOT NULL,
    status TEXT NOT NULL, requested INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS fleet_tasks (
    member_id INTEGER, label TEXT, kind TEXT, revision TEXT, status TEXT,
    requested INTEGER, membership_revision INTEGER, PRIMARY KEY(member_id,label)
);
CREATE TABLE IF NOT EXISTS device_programs (
    member_id INTEGER PRIMARY KEY, data TEXT NOT NULL, revision INTEGER NOT NULL, status TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS pairings (
    member_id INTEGER PRIMARY KEY, code TEXT, attempts INTEGER DEFAULT 0
);
CREATE TABLE IF NOT EXISTS profiles (
    node TEXT PRIMARY KEY, data TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS reports (
    member_id INTEGER, at INTEGER, data TEXT NOT NULL, PRIMARY KEY(member_id, at)
);
CREATE INDEX IF NOT EXISTS report_time ON reports(at);
CREATE TABLE IF NOT EXISTS incidents (
    id INTEGER PRIMARY KEY, subject TEXT, issue TEXT, opened INTEGER, closed INTEGER, delivery TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS ongoing ON incidents(subject) WHERE closed IS NULL;
CREATE TABLE IF NOT EXISTS observations (
    subject TEXT, at INTEGER, issue TEXT, PRIMARY KEY(subject,at)
);
CREATE INDEX IF NOT EXISTS observation_time ON observations(at);
CREATE TABLE IF NOT EXISTS channels (
    name TEXT PRIMARY KEY, revision INTEGER NOT NULL, data TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS switches (
    id INTEGER PRIMARY KEY, name TEXT, at INTEGER, selected TEXT, reason TEXT
);
"""
