"""Build recommendation shelves from ratings, playback, and cached TMDB data."""

from __future__ import annotations

import re
from collections import Counter, defaultdict, deque
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from math import log, sqrt

from .db import Store, is_watched, media_identity

TIER_WEIGHT = {"dislike": -2.0, "like": 1.0, "love": 2.2}
FEATURE_GROUPS = {
    "director": "directors", "writer": "writers", "creator": "creators",
    "cast": "cast", "studio": "productionCompanies", "network": "networks",
    "keyword": "keywords",
}
FEATURE_WEIGHT = {"director": 2, "writer": 1.6, "creator": 2, "cast": 0.7,
                  "studio": 0.6, "network": 0.6, "keyword": 1.1,
                  "genre": 0.45, "decade": 0.18, "collection": 1.8}
PEOPLE = {"director", "writer", "creator", "cast"}


def _date(event: dict) -> datetime:
    stamp = event.get("lastPlayedDate") or event.get("ts")
    try:
        when = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        return when if when.tzinfo else when.replace(tzinfo=timezone.utc)
    except (AttributeError, ValueError, OverflowError):
        return datetime.min.replace(tzinfo=timezone.utc)


def _number(value, default=0):
    try:
        return float(value) if value is not None else default
    except (TypeError, ValueError):
        return default


def _imported_tier(event):
    score = _number(event.get("rating"), -1)
    if 8.5 <= score <= 10:
        return "love"
    if 5.5 <= score < 8.5:
        return "like"
    if 0 <= score <= 4.5:
        return "dislike"
    return None


def _episode(event):
    if event.get("episodeNumber") is not None:
        return event.get("seasonNumber") or 1, event["episodeNumber"]
    if event.get("episodeTitle"):
        return event.get("itemId") or event["episodeTitle"]
    return None


def _playback_signal(kind, entries, watched, now):
    playback = sorted((_date(event), index, event) for index, event in enumerate(entries)
                      if event.get("source") not in ("manual_watched", "manual_rating")
                      and (is_watched(event) or _number(event.get("watchedPercent")) > 0
                           or event.get("source") == "watch_progress"))
    completed = defaultdict(list)
    window = deque()
    binge = False
    for date, _, event in playback:
        if not is_watched(event) or date.year == 1:
            continue
        episode = _episode(event) if kind == "tv" else None
        completed[episode].append(date)
        if episode is not None:
            window.append((date, episode))
            while date - window[0][0] > timedelta(days=3):
                window.popleft()
            binge |= len({key for _, key in window}) >= 3
    if watched and any(dates[-1] - dates[0] > timedelta(days=1) for dates in completed.values()):
        return "rewatch", 2.2
    if watched and binge:
        return "binge", 2.2
    if playback:
        date, _, last = playback[-1]
        if date.year > 1 and now - date >= timedelta(days=7):
            episodes = {_episode(event) for _, _, event in playback} - {None}
            if (kind == "tv" and episodes and len(episodes) == 1
                    and last.get("episodeNumber") in (None, 1, "1")
                    and (last.get("seasonNumber") or 1) in (1, "1")):
                return "stalled", -0.6
            if 25 <= _number(last.get("watchedPercent")) <= 55 and not is_watched(last):
                return "abandoned", -0.6
    return ("completed", 0.8) if watched else (None, 0)


def _signals(history, now):
    grouped = defaultdict(list)
    for event in history["entries"]:
        if event.get("source") in ("watchlist", "manual_watchlist"):
            continue
        identity = media_identity(event)
        if identity[1]:
            grouped[identity].append(event)
    for (kind, media_id), entries in grouped.items():
        ordered = sorted(entries, key=_date)
        event = {}
        for row in ordered:
            event.update({key: value for key, value in row.items()
                          if key not in ("ts", "lastPlayedDate") and value not in (None, "", [])})
        event["ts"] = _date(ordered[-1]).isoformat()
        tier = history["ratings"].get(f"{kind}-{media_id}")
        if not tier:
            imports = [row for row in entries if row.get("source") in ("letterboxd", "trakt", "simkl")
                       and row.get("rating") is not None]
            if imports:
                tier = _imported_tier(max(reversed(imports), key=_date))
        if tier:
            yield (kind, media_id), event, tier, TIER_WEIGHT[tier]
        else:
            signal, weight = _playback_signal(kind, entries, (kind, media_id) in history["watched"], now)
            if weight:
                yield (kind, media_id), event, signal, weight


def _prefix(title):
    title = str(title or "").casefold().strip()
    prefix = re.split(r":|\s+[–—-]\s+|\s+(?:part|chapter|episode)\s+", title, maxsplit=1)[0]
    return re.sub(r"\s+(?:\d+|ii|iii|iv|vi{0,3}|ix|x)$", "", prefix).strip()


def _features(item):
    features = {f"{role}:{row['id']}": row.get("name") for role, field in FEATURE_GROUPS.items()
                for row in item.get(field) or [] if row.get("id")}
    genres = item.get("genres") or []
    ids = item.get("genreIds") or []
    if ids:
        features.update({f"genre:{key}": genres[index] if len(genres) == len(ids) else None
                         for index, key in enumerate(ids)})
    else:
        features.update({f"genre:{name.casefold()}": name for name in genres})
    year = str(item.get("year") or "")
    if len(year) == 4 and year.isascii() and year.isdigit():
        decade = f"{year[:3]}0s"
        features[f"decade:{decade}"] = decade
    if item.get("collectionId"):
        features[f"collection:{item['collectionId']}"] = item.get("collectionName")
    return features


def _diverse(items, franchise, limit, early_limit=0):
    selected, deferred, counts = [], [], Counter()

    def admit(item, groups):
        if len(selected) < limit and all(counts[group] < 2 for group in groups):
            selected.append(item)
            counts.update(groups)

    for item in items:
        groups = franchise(item)
        if len(selected) < early_limit and any(counts[group] for group in groups):
            deferred.append((item, groups))
            continue
        admit(item, groups)
        if len(selected) == early_limit and deferred:
            for repeat, repeat_groups in deferred:
                admit(repeat, repeat_groups)
            deferred.clear()
        if len(selected) >= limit:
            break
    return selected


def _related_reason(anchor):
    _, _, title, signal, _ = anchor
    action = {"love": "loved", "like": "liked", "rewatch": "rewatched", "binge": "binged"}
    return f"Because you {action.get(signal, 'watched')} {title}"


def _excluded(library_ids, watched):
    excluded = set(watched)
    for item in library_ids:
        if isinstance(item, dict):
            excluded.add(media_identity(item))
        elif str(item).isdigit():
            excluded.update((kind, str(int(item))) for kind in ("movie", "tv"))
        else:
            kind, _, media_id = str(item).partition("-")
            if kind in ("movie", "tv") and media_id.isdigit():
                excluded.add((kind, str(int(media_id))))
    return excluded


def recommend(store: Store, fetcher, library_ids=(), now: datetime | None = None) -> dict:
    """Build shelves using a TMDB-compatible fetcher and one history snapshot."""
    now = now or datetime.now(timezone.utc)
    history = store.history()
    signals = list(_signals(history, now))
    excluded = _excluded(library_ids, history["watched"])
    excluded.update(identity for identity, _, signal, _ in signals if signal in ("dislike", "like", "love"))
    excluded_titles = {(kind, identity[6:].rsplit(":", 1)[0]) for kind, identity in excluded
                       if identity.startswith("title:")}

    def hydrate(identity, item):
        kind, media_id = identity
        if not media_id.isdigit():
            return item
        details = fetcher.metadata(kind, int(media_id)) or {}
        return {**item, **{key: value for key, value in details.items()
                           if value is not None and value != [] and value != ""}}

    signals.sort(key=lambda row: abs(row[3]) / (1 + max(0, (now - _date(row[1])).days) / 180),
                 reverse=True)
    scores, names, counts = Counter(), {}, Counter()
    genres, decades, behavior = Counter(), Counter(), Counter()
    anchors, documents = [], []
    with ThreadPoolExecutor(max_workers=8) as workers:
        # Bound upstream detail lookups while retaining stored features on older entries.
        head = signals[:40]
        details = workers.map(lambda row: hydrate(*row[:2]), head)
        for (identity, _, signal, weight), info in zip(head, details):
            documents.append((identity, info, signal, weight))
        documents.extend(signals[len(head):])

    for identity, info, signal, weight in documents:
        traits = _features(info)
        counts.update(traits.keys())
        names.update({key: name for key, name in traits.items() if name})
        for key in traits:
            scores[key] += weight
        for genre in info.get("genres") or []:
            genres[genre] += weight
        for key in traits:
            if key.startswith("decade:"):
                decades[int(key[7:-1])] += weight
        behavior[signal] += 1
        if weight > 0 and info.get("title"):
            age = max(0, (now - _date(info)).days) if _date(info).year > 1 else 365
            anchors.append((weight / (1 + age / 180), identity, info["title"], signal, traits))
    for key in scores:
        role = key.split(":")[0]
        scores[key] *= FEATURE_WEIGHT[role] * (1 + log((1 + len(documents)) / (1 + counts[key])))
    anchors.sort(key=lambda anchor: anchor[0], reverse=True)

    candidates, related_rows = {}, []
    sources = defaultdict(dict)

    def add(items, pool, limit, anchor=None, person=None):
        found = []
        for rank, item in enumerate(items):
            identity = media_identity(item)
            title = " ".join(str(item.get("title") or "").casefold().split())
            if (not identity[1].isdigit() or identity in excluded or identity in found
                    or (identity[0], title) in excluded_titles):
                continue
            found.append(identity)
            candidates[identity] = {**candidates.get(identity, {}),
                                    **{key: value for key, value in item.items() if value is not None}}
            strength = (anchor[0] if anchor else 0.25) / (1 + rank / 5)
            previous = sources[identity].get(pool)
            if not previous or strength > previous[0]:
                sources[identity][pool] = strength, anchor or person
            if len(found) >= limit:
                break
        return found

    for anchor in [row for row in anchors if row[1][1].isdigit()][:6]:
        _, (kind, media_id), _, _, _ = anchor
        ids = add(fetcher.related(kind, int(media_id)), "related", 12, anchor)
        if ids:
            related_rows.append((anchor, ids))

    def top_ids(roles, limit):
        return list(dict.fromkeys(key.split(":", 1)[1] for key, score in scores.most_common()
                                  if score > 0 and key.split(":")[0] in roles
                                  and key.split(":", 1)[1].isdigit()))[:limit]

    person_credits = getattr(fetcher, "person_credits", None)
    if person_credits:
        for person_id in top_ids(PEOPLE, 5):
            name = next((names[key] for key, score in scores.most_common()
                         if score > 0 and key.split(":")[0] in PEOPLE
                         and key.endswith(f":{person_id}") and key in names), None)
            add(person_credits(int(person_id)), "person", 8, person=name)
    discover = getattr(fetcher, "discover", None)
    for kind in ("movie", "tv"):
        if discover:
            filters = {"genre_ids": top_ids({"genre"}, 1),
                       "keyword_ids": top_ids({"keyword"}, 1),
                       "company_ids": top_ids({"studio"}, 1)}
            if any(filters.values()):
                add(discover(kind, **filters), "discover", 12)
                if filters["keyword_ids"] and sum(bool(values) for values in filters.values()) > 1:
                    add(discover(kind, keyword_ids=filters["keyword_ids"]), "discover", 8)
        if hasattr(fetcher, "trending"):
            add(fetcher.trending(kind), "trending", 16)
        elif hasattr(fetcher, "popular"):
            add(fetcher.popular(kind), "popular", 16)

    def rank(identity, item):
        traits = _features(item)
        affinity = sum(scores[key] for key in traits) / sqrt(max(1, len(traits)))
        pools = sources[identity]
        if set(pools) == {"trending"} and anchors and affinity <= 0:
            return None
        average, votes = _number(item.get("voteAverage"), 6.5), _number(item.get("voteCount"), 30)
        quality = (votes * average + 30 * 6.5) / (votes + 30)
        strong = any(scores[key] >= 4 and key.split(":")[0] in
                     {"director", "creator", "writer", "collection"} for key in traits)
        if average < 5.8 and (quality < 5.8 or votes < 20) and not strong:
            return None
        quality_bonus = (quality - 6.5) * 0.35
        if votes < 20 and not strong:
            quality_bonus -= 0.45
        if average < 5.8 and not strong:
            quality_bonus -= 0.6
        related = pools.get("related")
        director = next((title for _, _, title, _, features in anchors
                         if any(key.startswith("director:") and scores[key] > 0 and key in features
                                for key in traits)), None)
        if related:
            reason = _related_reason(related[1])
        elif director:
            reason = f"Same director as {director}"
        elif "trending" in pools:
            reason = "Trending · matches your taste" if affinity > 0 else "Trending this week"
        else:
            labels = list(dict.fromkeys(names[key] for key, score in scores.most_common()
                                        if score > 0 and key in traits and names.get(key)))[:2]
            person = pools.get("person", (0, None))[1]
            if labels:
                reason = f"Matches your {' · '.join(labels)} taste"
            elif person:
                reason = f"From {person}’s filmography"
            elif "discover" in pools:
                reason = "Found through your taste profile"
            else:
                reason = "Popular with viewers"
        total = affinity + quality_bonus + sum(strength for strength, _ in pools.values())
        return total, {**item, "reason": reason}

    # Pre-rank candidates using list-level fields so cold requests only hydrate top candidates.
    def pre_score(pair):
        identity, item = pair
        traits = _features(item)
        affinity = sum(scores[key] for key in traits) / sqrt(max(1, len(traits)))
        pool_sum = sum(strength for strength, _ in sources[identity].values())
        avg = _number(item.get("voteAverage"), 6.5)
        return affinity + pool_sum + (avg - 6.5) * 0.2

    ordered_candidates = sorted(candidates.items(), key=pre_score, reverse=True)
    hydrate_limit = 32
    to_hydrate = ordered_candidates[:hydrate_limit]
    passthrough = ordered_candidates[hydrate_limit:]

    with ThreadPoolExecutor(max_workers=8) as workers:
        def candidate_details(pair):
            identity, item = pair
            info = hydrate(identity, item)
            if item.get("title"):
                info["title"] = item["title"]
            return info

        enriched = list(workers.map(candidate_details, to_hydrate))
        ranked = {}
        for (identity, _), item in zip(to_hydrate, enriched):
            if (result := rank(identity, item)) is not None:
                ranked[identity] = result
        for identity, item in passthrough:
            if (result := rank(identity, item)) is not None:
                ranked[identity] = result

    prefix_collections = defaultdict(set)
    for _, item in ranked.values():
        if item.get("collectionId"):
            prefix_collections[_prefix(item.get("title"))].add(str(item["collectionId"]))

    def franchise(item):
        prefix = _prefix(item.get("title"))
        groups = {("prefix", prefix)} if prefix else set()
        if item.get("collectionId"):
            groups.add(("collection", str(item["collectionId"])))
        elif len(prefix_collections[prefix]) == 1:
            groups.add(("collection", next(iter(prefix_collections[prefix]))))
        return groups

    top = [item for _, item in sorted(ranked.values(), key=lambda row: row[0], reverse=True)]
    shelves = [{"title": "Top Picks For You", "items": _diverse(top, franchise, 20, early_limit=6)}]
    for anchor, ids in related_rows:
        items = sorted((ranked[key] for key in ids if key in ranked),
                       key=lambda row: row[0], reverse=True)
        if items:
            reason = _related_reason(anchor)
            row = [{**item, "reason": reason} for _, item in items]
            shelves.append({"title": f"Because You Watched {anchor[2]}",
                            "items": _diverse(row, franchise, 12)})
        if len(shelves) >= 4:
            break
    return {"shelves": shelves, "profile": {
        "genres": dict(genres.most_common()), "decades": dict(decades.most_common()),
        "anchors": [title for _, _, title, _, _ in anchors[:3]],
        "featureScores": dict(scores.most_common()), "signals": dict(behavior),
    }}
