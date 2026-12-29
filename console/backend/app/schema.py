SCHEMA = """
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
