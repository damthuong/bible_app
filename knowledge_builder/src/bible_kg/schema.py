"""Shared SQLite schema for bible_knowledge.db and staging pipeline tables."""

import sqlite3

SCHEMA_VERSION = "1"

_KNOWLEDGE_DDL = """
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT
);

CREATE TABLE IF NOT EXISTS books (
    id INTEGER PRIMARY KEY,
    slug TEXT UNIQUE NOT NULL,
    name TEXT NOT NULL,
    testament TEXT NOT NULL,
    chapter_count INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS passages (
    id INTEGER PRIMARY KEY,
    book_slug TEXT NOT NULL,
    chapter INTEGER NOT NULL,
    start_verse INTEGER NOT NULL,
    end_verse INTEGER NOT NULL,
    title TEXT,
    summary TEXT
);

CREATE TABLE IF NOT EXISTS verses (
    id INTEGER PRIMARY KEY,
    book_slug TEXT NOT NULL,
    chapter INTEGER NOT NULL,
    verse INTEGER NOT NULL,
    passage_id INTEGER,
    text TEXT NOT NULL,
    UNIQUE(book_slug, chapter, verse)
);

CREATE VIRTUAL TABLE IF NOT EXISTS verses_fts USING fts5(
    verse_id UNINDEXED,
    book_slug UNINDEXED,
    chapter UNINDEXED,
    verse UNINDEXED,
    text,
    text_ascii,
    tokenize='unicode61 remove_diacritics 0'
);

CREATE TABLE IF NOT EXISTS entities (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    canonical_name TEXT UNIQUE NOT NULL,
    type TEXT NOT NULL,
    description TEXT
);

CREATE TABLE IF NOT EXISTS entity_aliases (
    alias TEXT NOT NULL,
    entity_id INTEGER NOT NULL,
    PRIMARY KEY(alias, entity_id)
);

CREATE TABLE IF NOT EXISTS relations (
    id INTEGER PRIMARY KEY,
    source_entity_id INTEGER NOT NULL,
    target_entity_id INTEGER NOT NULL,
    relation_type TEXT NOT NULL,
    description TEXT,
    weight REAL DEFAULT 1.0
);

CREATE TABLE IF NOT EXISTS entity_passages (
    entity_id INTEGER NOT NULL,
    passage_id INTEGER NOT NULL,
    relevance REAL DEFAULT 1.0,
    PRIMARY KEY(entity_id, passage_id)
);

CREATE TABLE IF NOT EXISTS cross_references (
    id INTEGER PRIMARY KEY,
    from_verse_id INTEGER NOT NULL,
    to_book_slug TEXT NOT NULL,
    to_chapter INTEGER NOT NULL,
    to_verse_start INTEGER NOT NULL,
    to_verse_end INTEGER NOT NULL,
    source TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS passage_embeddings (
    passage_id INTEGER PRIMARY KEY,
    vec BLOB NOT NULL
);

CREATE TABLE IF NOT EXISTS entity_embeddings (
    entity_id INTEGER PRIMARY KEY,
    vec BLOB NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_verses_book_chapter ON verses(book_slug, chapter);
CREATE INDEX IF NOT EXISTS idx_passages_book_chapter ON passages(book_slug, chapter);
CREATE INDEX IF NOT EXISTS idx_entity_passages_entity ON entity_passages(entity_id);
CREATE INDEX IF NOT EXISTS idx_entity_passages_passage ON entity_passages(passage_id);
CREATE INDEX IF NOT EXISTS idx_relations_source ON relations(source_entity_id);
CREATE INDEX IF NOT EXISTS idx_relations_target ON relations(target_entity_id);
CREATE INDEX IF NOT EXISTS idx_cross_references_from_verse ON cross_references(from_verse_id);
"""

_STAGING_DDL = """
CREATE TABLE IF NOT EXISTS chapter_checkpoints (
    book_slug TEXT NOT NULL,
    chapter INTEGER NOT NULL,
    stage TEXT NOT NULL,
    status TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(book_slug, chapter, stage)
);

CREATE TABLE IF NOT EXISTS raw_entities (
    id INTEGER PRIMARY KEY,
    passage_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    type TEXT NOT NULL,
    aliases_json TEXT NOT NULL,
    description TEXT
);

CREATE TABLE IF NOT EXISTS raw_relations (
    id INTEGER PRIMARY KEY,
    passage_id INTEGER NOT NULL,
    source_name TEXT NOT NULL,
    target_name TEXT NOT NULL,
    relation_type TEXT NOT NULL,
    description TEXT
);
"""


def init_knowledge_db(conn: sqlite3.Connection) -> None:
    """Create all 12 contract tables and indexes for bible_knowledge.db."""
    conn.executescript(_KNOWLEDGE_DDL)
    conn.commit()


def init_staging_db(conn: sqlite3.Connection) -> None:
    """Create contract tables plus staging tables for resumable pipeline stages."""
    init_knowledge_db(conn)
    conn.executescript(_STAGING_DDL)
    conn.commit()
