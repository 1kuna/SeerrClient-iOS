"""Build shelves from a recency- and rating-weighted watch profile."""

from __future__ import annotations

from collections import Counter
from datetime import datetime, timezone

from .db import Store, media_identity


def _recency(event: dict, now: datetime) -> float:
    stamp = event.get("lastPlayedDate") or event.get("ts")
    try:
        when = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        if when.tzinfo is None:
            when = when.replace(tzinfo=timezone.utc)
        days = max(0, (now - when).days)
    except (AttributeError, ValueError, OverflowError):
        days = 365
    return 1 / (1 + days / 180)


def _decade(item: dict) -> int | None:
    try:
        return int(item.get("year")) // 10 * 10
    except (ValueError, TypeError):
        return None


def recommend(store: Store, fetcher, library_ids=(), now: datetime | None = None) -> dict:
    """Fetcher exposes metadata(kind, id), related(kind, id), and popular(kind)."""
    now = now or datetime.now(timezone.utc)
    history = store.history()
    watched = history["watched"]
    excluded = set(watched)
    for item in library_ids:
        if isinstance(item, dict):
            excluded.add(media_identity(item))
        else:
            value = str(item)
            kind, separator, media_id = value.partition("-")
            if separator and kind in ("movie", "tv") and media_id.isdigit():
                excluded.add((kind, str(int(media_id))))
            elif value.isdigit():
                excluded.update((kind, str(int(value))) for kind in ("movie", "tv"))
    watched_titles = {(kind, identity.split(":", 1)[1].rsplit(":", 1)[0])
                      for kind, identity in watched if identity.startswith("title:")}
    anchors = {}
    for event in history["entries"]:
        identity = media_identity(event)
        if identity not in watched:
            continue
        try:
            rating = min(10, max(0, float(event.get("rating") or 6)))
        except (TypeError, ValueError):
            rating = 6
        weight = _recency(event, now) * (rating / 5) ** 2
        if identity not in anchors or weight > anchors[identity][0]:
            anchors[identity] = (weight, event)
    genres = Counter()
    decades = Counter()
    candidates = {}
    rows = []

    def eligible(items):
        used = set()
        for item in items:
            identity = media_identity(item)
            title = " ".join(str(item.get("title") or "").casefold().split())
            if (identity[1].isdigit() and identity not in excluded and identity not in used
                    and (identity[0], title) not in watched_titles):
                used.add(identity)
                yield identity, item

    ordered = sorted(anchors.items(), key=lambda pair: pair[1][0], reverse=True)[:20]
    for index, ((kind, media_id), (weight, event)) in enumerate(ordered):
        metadata = fetcher.metadata(kind, int(media_id)) if media_id.isdigit() and index < 8 else {}
        info = {**event, **{key: value for key, value in metadata.items() if value}}
        for genre in info.get("genres") or []:
            genres[genre] += weight
        decade = _decade(info)
        if decade:
            decades[decade] += weight
        if len(rows) < 3 and index < 6 and media_id.isdigit() and info.get("title"):
            results = list(eligible(fetcher.related(kind, int(media_id))))[:12]
            if results:
                rows.append({"title": f"Because You Watched {info['title']}",
                             "items": [item for _, item in results]})
                for rank, (identity, item) in enumerate(results):
                    previous, _ = candidates.get(identity, (0, None))
                    candidates[identity] = (previous + weight / (1 + rank / 5), item)
    for kind in ("movie", "tv"):
        for rank, (identity, item) in enumerate(eligible(fetcher.popular(kind))):
            candidates.setdefault(identity, (0.2 / (rank + 1), item))

    def rank(candidate):
        weight, item = candidate
        return weight + 0.25 * sum(genres[g] for g in item.get("genres") or []) + (
            0.15 * decades[_decade(item)]
        )

    top = sorted(candidates.values(), key=rank, reverse=True)[:20]
    return {"shelves": [{"title": "Top Picks For You", "items": [item for _, item in top]}, *rows],
            "profile": {"genres": dict(genres.most_common()), "decades": dict(decades.most_common()),
                        "anchors": [event.get("title") for _, (_, event) in ordered[:3]]}}
