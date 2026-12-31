"""Data models for the Bible Knowledge Graph pipeline."""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum

from pydantic import BaseModel, Field


class EntityType(str, Enum):
    """Canonical entity types in the Bible Knowledge Graph."""

    PERSON = "PERSON"
    PLACE = "PLACE"
    EVENT = "EVENT"
    THEME = "THEME"
    CONCEPT = "CONCEPT"
    GROUP = "GROUP"
    OBJECT = "OBJECT"


@dataclass(slots=True)
class Book:
    """A book of the Bible."""

    slug: str
    name: str
    testament: str  # 'OT' or 'NT'
    chapter_count: int


@dataclass(slots=True)
class Verse:
    """A single Bible verse."""

    book_slug: str
    chapter: int
    verse: int
    text: str


@dataclass(slots=True)
class Passage:
    """A pericope / passage grouping one or more verses."""

    book_slug: str
    chapter: int
    start_verse: int
    end_verse: int
    title: str | None = None
    summary: str | None = None


@dataclass(slots=True)
class CrossRef:
    """A directional cross-reference between a verse and a target verse range."""

    from_book_slug: str
    from_chapter: int
    from_verse: int
    to_book_slug: str
    to_chapter: int
    to_verse_start: int
    to_verse_end: int
    source: str = "httlvn"


class ExtractedEntity(BaseModel):
    """Entity extracted from a passage by the LLM."""

    name: str
    type: EntityType
    aliases: list[str] = Field(default_factory=list)
    description: str = ""


class ExtractedRelation(BaseModel):
    """Relation between two entities extracted from a passage."""

    source: str
    target: str
    relation_type: str
    description: str = ""


class ExtractedPassageKG(BaseModel):
    """Knowledge graph extracted for a single passage."""

    start_verse: int
    end_verse: int
    summary: str
    entities: list[ExtractedEntity] = Field(default_factory=list)
    relations: list[ExtractedRelation] = Field(default_factory=list)


class ExtractedChapterKG(BaseModel):
    """Knowledge graph extracted for an entire chapter."""

    passages: list[ExtractedPassageKG] = Field(default_factory=list)
