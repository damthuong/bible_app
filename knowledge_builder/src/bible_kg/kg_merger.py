"""Merge staged raw entities and relations into deduplicated KG tables."""

from __future__ import annotations

import json
import sqlite3
from collections import Counter, defaultdict
from dataclasses import dataclass, field

from bible_kg.text_utils import normalize_entity_key, strip_vietnamese


class _UnionFind:
    """Disjoint-set structure for merging matching entity keys."""

    def __init__(self) -> None:
        self._parent: dict[tuple[str, str], tuple[str, str]] = {}

    def add(self, item: tuple[str, str]) -> None:
        if item not in self._parent:
            self._parent[item] = item

    def find(self, item: tuple[str, str]) -> tuple[str, str]:
        parent = self._parent.setdefault(item, item)
        if parent != item:
            self._parent[item] = self.find(parent)
        return self._parent[item]

    def union(self, a: tuple[str, str], b: tuple[str, str]) -> None:
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            self._parent[rb] = ra


@dataclass
class _EntityCluster:
    etype: str
    names: list[str] = field(default_factory=list)
    aliases: list[str] = field(default_factory=list)
    descriptions: list[str] = field(default_factory=list)
    passage_counts: Counter[int] = field(default_factory=Counter)
    primary_keys_by_passage: list[tuple[int, str]] = field(default_factory=list)
    alias_keys_by_passage: list[tuple[int, str]] = field(default_factory=list)


def _parse_aliases(aliases_json: str | None) -> list[str]:
    if not aliases_json:
        return []
    try:
        parsed = json.loads(aliases_json)
    except (json.JSONDecodeError, TypeError):
        return []
    if not isinstance(parsed, list):
        return []
    return [str(item).strip() for item in parsed if item is not None and str(item).strip()]


def _pick_display_name(names: list[str]) -> str:
    counts: Counter[str] = Counter()
    first_idx: dict[str, int] = {}
    for idx, name in enumerate(names):
        counts[name] += 1
        first_idx.setdefault(name, idx)

    return max(
        counts,
        key=lambda n: (
            1 if strip_vietnamese(n) != n else 0,
            counts[n],
            len(n),
            -first_idx[n],
        ),
    )


def _pick_longest(texts: list[str]) -> str:
    non_empty = [t for t in texts if t]
    return max(non_empty, key=len) if non_empty else ""


def _resolve_endpoint(
    passage_id: int,
    raw_name: str,
    passage_primary: dict[tuple[int, str], int],
    passage_alias: dict[tuple[int, str], int],
    global_primary: dict[str, int],
    global_alias: dict[str, int],
) -> int | None:
    key = normalize_entity_key(raw_name)
    if not key:
        return None
    for mapping, lookup_key in (
        (passage_primary, (passage_id, key)),
        (passage_alias, (passage_id, key)),
        (global_primary, key),
        (global_alias, key),
    ):
        if lookup_key in mapping:
            return mapping[lookup_key]
    return None


def merge_knowledge_graph(conn: sqlite3.Connection) -> dict[str, int]:
    """Deduplicate raw_entities and raw_relations into KG tables atomically."""
    with conn:
        raw_entities = conn.execute(
            """
            SELECT passage_id, name, type, aliases_json, description
            FROM raw_entities
            ORDER BY id
            """
        ).fetchall()

        raw_relations = conn.execute(
            """
            SELECT passage_id, source_name, target_name, relation_type, description
            FROM raw_relations
            ORDER BY id
            """
        ).fetchall()

        # Clear derived KG tables cleanly for idempotent rebuilds.
        conn.execute("DELETE FROM entity_embeddings")
        conn.execute("DELETE FROM entity_aliases")
        conn.execute("DELETE FROM entity_passages")
        conn.execute("DELETE FROM relations")
        conn.execute("DELETE FROM entities")

        records: list[tuple[int, str, str, str, list[str], str]] = []
        primary_nodes: set[tuple[str, str]] = set()
        uf = _UnionFind()

        for passage_id, raw_name, raw_type, aliases_json, raw_desc in raw_entities:
            name = (raw_name or "").strip()
            norm_name = normalize_entity_key(name)
            if not norm_name:
                continue
            etype = (raw_type or "").strip().upper() or "CONCEPT"
            aliases = _parse_aliases(aliases_json)
            desc = (raw_desc or "").strip()

            node = (etype, norm_name)
            uf.add(node)
            primary_nodes.add(node)
            records.append((int(passage_id), name, etype, norm_name, aliases, desc))

        for _, _, etype, norm_name, aliases, _ in records:
            node = (etype, norm_name)
            for alias in aliases:
                norm_alias = normalize_entity_key(alias)
                if not norm_alias:
                    continue
                alias_node = (etype, norm_alias)
                if alias_node in primary_nodes:
                    uf.union(node, alias_node)

        clusters_by_root: dict[tuple[str, str], _EntityCluster] = {}
        for passage_id, name, etype, norm_name, aliases, desc in records:
            root = uf.find((etype, norm_name))
            cluster = clusters_by_root.get(root)
            if cluster is None:
                cluster = _EntityCluster(etype=etype)
                clusters_by_root[root] = cluster

            cluster.names.append(name)
            cluster.aliases.extend(aliases)
            if desc:
                cluster.descriptions.append(desc)
            cluster.passage_counts[passage_id] += 1
            cluster.primary_keys_by_passage.append((passage_id, norm_name))
            for alias in aliases:
                norm_alias = normalize_entity_key(alias)
                if norm_alias:
                    cluster.alias_keys_by_passage.append((passage_id, norm_alias))

        clusters = list(clusters_by_root.values())
        cluster_display: list[tuple[_EntityCluster, str, str, str]] = []
        base_key_counts: Counter[str] = Counter()
        for cluster in clusters:
            best_name = _pick_display_name(cluster.names)
            best_desc = _pick_longest(cluster.descriptions)
            base_key = normalize_entity_key(best_name)
            base_key_counts[base_key] += 1
            cluster_display.append((cluster, best_name, best_desc, base_key))

        passage_primary: dict[tuple[int, str], int] = {}
        passage_alias: dict[tuple[int, str], int] = {}
        global_primary_candidates: dict[str, list[tuple[int, int]]] = defaultdict(list)
        global_alias_candidates: dict[str, list[tuple[int, int]]] = defaultdict(list)

        entity_count = 0
        alias_rows: list[tuple[str, int]] = []
        passage_rows: list[tuple[int, int, float]] = []

        for cluster, best_name, best_desc, base_key in cluster_display:
            canonical_name = (
                f"{base_key}:{cluster.etype.lower()}"
                if base_key_counts[base_key] > 1
                else base_key
            )
            cur = conn.execute(
                """
                INSERT INTO entities (name, canonical_name, type, description)
                VALUES (?, ?, ?, ?)
                """,
                (best_name, canonical_name, cluster.etype, best_desc),
            )
            entity_id = int(cur.lastrowid)
            entity_count += 1

            mention_score = sum(cluster.passage_counts.values())
            for p_id, key in cluster.primary_keys_by_passage:
                passage_primary.setdefault((p_id, key), entity_id)
                global_primary_candidates[key].append((mention_score, entity_id))
            for p_id, key in cluster.alias_keys_by_passage:
                passage_alias.setdefault((p_id, key), entity_id)
                global_alias_candidates[key].append((mention_score, entity_id))

            alias_variants: set[str] = set()
            for variant in [*cluster.names, *cluster.aliases]:
                cleaned = variant.strip()
                if not cleaned:
                    continue
                alias_variants.add(cleaned)
                stripped = strip_vietnamese(cleaned).strip()
                if stripped:
                    alias_variants.add(stripped)
            for alias_text in sorted(alias_variants):
                alias_rows.append((alias_text, entity_id))

            for p_id, count in sorted(cluster.passage_counts.items()):
                passage_rows.append((entity_id, p_id, float(count)))

        if alias_rows:
            conn.executemany(
                "INSERT INTO entity_aliases (alias, entity_id) VALUES (?, ?)",
                alias_rows,
            )
        if passage_rows:
            conn.executemany(
                "INSERT INTO entity_passages (entity_id, passage_id, relevance) VALUES (?, ?, ?)",
                passage_rows,
            )

        global_primary = {
            key: max(cands, key=lambda item: (item[0], -item[1]))[1]
            for key, cands in global_primary_candidates.items()
        }
        global_alias = {
            key: max(cands, key=lambda item: (item[0], -item[1]))[1]
            for key, cands in global_alias_candidates.items()
        }

        rel_groups: dict[tuple[int, int, str], dict[str, object]] = {}
        for passage_id, source_name, target_name, rel_type, raw_desc in raw_relations:
            p_id = int(passage_id)
            src_id = _resolve_endpoint(
                p_id,
                source_name or "",
                passage_primary,
                passage_alias,
                global_primary,
                global_alias,
            )
            tgt_id = _resolve_endpoint(
                p_id,
                target_name or "",
                passage_primary,
                passage_alias,
                global_primary,
                global_alias,
            )
            if src_id is None or tgt_id is None or src_id == tgt_id:
                continue

            cleaned_rel_type = (rel_type or "").strip()
            norm_rel = normalize_entity_key(cleaned_rel_type)
            if not norm_rel:
                continue

            group_key = (src_id, tgt_id, norm_rel)
            group = rel_groups.get(group_key)
            if group is None:
                group = {
                    "types": Counter(),
                    "descriptions": [],
                    "weight": 0.0,
                }
                rel_groups[group_key] = group

            group["types"][cleaned_rel_type] += 1  # type: ignore[index]
            desc = (raw_desc or "").strip()
            if desc:
                group["descriptions"].append(desc)  # type: ignore[attr-defined]
            group["weight"] = float(group["weight"]) + 1.0

        relation_rows: list[tuple[int, int, str, str, float]] = []
        for (src_id, tgt_id, _), group in rel_groups.items():
            type_counts: Counter[str] = group["types"]  # type: ignore[assignment]
            best_rel_type = max(type_counts, key=lambda t: (type_counts[t], t))
            best_rel_desc = _pick_longest(group["descriptions"])  # type: ignore[arg-type]
            relation_rows.append(
                (src_id, tgt_id, best_rel_type, best_rel_desc, float(group["weight"]))
            )

        if relation_rows:
            conn.executemany(
                """
                INSERT INTO relations (
                    source_entity_id, target_entity_id, relation_type, description, weight
                )
                VALUES (?, ?, ?, ?, ?)
                """,
                relation_rows,
            )

    return {
        "entities": entity_count,
        "aliases": len(alias_rows),
        "relations": len(relation_rows),
        "entity_passages": len(passage_rows),
    }
