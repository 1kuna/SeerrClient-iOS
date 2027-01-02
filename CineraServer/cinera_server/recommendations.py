"""Build recommendation shelves from ratings, playback, and cached TMDB data."""

from __future__ import annotations

import re
from collections import Counter, defaultdict, deque
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from math import asinh, log, log10, log2, sqrt
from typing import NamedTuple

from .db import Store, is_watched, media_identity

TIER_WEIGHT = {"dislike": -2.2, "like": 1.1, "love": 2.4}
FEATURE_GROUPS = {
    "director": "directors", "writer": "writers", "creator": "creators",
    "cast": "cast", "studio": "productionCompanies", "network": "networks",
    "keyword": "keywords",
}
FEATURE_WEIGHT = {"director": 2, "writer": 1.6, "creator": 2, "cast": 0.7,
                  "studio": 0.6, "network": 0.6, "keyword": 1.1,
                  "genre": 0.45, "decade": 0.18, "collection": 1.8}
CREATORS = {"director", "writer", "creator"}
PEOPLE = CREATORS | {"cast"}
KINDS = ("movie", "tv")


class Ranked(NamedTuple):
    score: float
    item: dict
    primary: tuple[str, str] | None
    creator_match: bool
    top_pick: bool
    gem: bool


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
    netflix_days = set()
    completed = defaultdict(list)
    window = deque()
    binge = False
    for date, _, event in playback:
        if not is_watched(event) or date.year == 1:
            continue
        if event.get("source") == "netflix" and kind == "tv":
            # Netflix exports viewing dates with no episode identifier for many rows.
            netflix_days.add(date.date())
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
    if watched and len(netflix_days) >= 4:
        return "netflix_multi_day", 1.4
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
    return ("completed", 0.7) if watched else (None, 0)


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


def _diverse(items, franchise, limit):
    selected, counts = [], Counter()
    for item in items:
        groups = franchise(item)
        if all(counts[group] < 2 for group in groups):
            selected.append(item)
            counts.update(groups)
        if len(selected) == limit:
            break
    return selected


def _balanced_anchors(anchors, *, per_kind, limit):
    by_kind = {kind: [row for row in anchors if row[1][0] == kind] for kind in KINDS}
    selected = {row[1] for rows in by_kind.values() for row in rows[:per_kind]}
    extras = [row[1] for row in anchors if row[1] not in selected]
    selected.update(extras[:limit - len(selected)])
    return [row for row in anchors if row[1] in selected]


def _people(anchors, scores, names):
    selected, counts = {}, Counter()
    for role_group in (CREATORS, {"cast"}):
        for anchor in anchors:
            keys = sorted((key for key in anchor[4] if key.split(":")[0] in role_group
                           and scores[key] > 0), key=scores.__getitem__, reverse=True)
            for key in keys:
                role, person_id = key.split(":")
                if counts[anchor[1]] == 2:
                    break
                if person_id.isdigit() and person_id not in selected:
                    selected[person_id] = (role, names.get(key), anchor)
                    counts[anchor[1]] += 1
                if len(selected) == 8:
                    return selected
    return selected


def _quality(item):
    average = _number(item.get("voteAverage"), 6.7)
    votes = max(0, _number(item.get("voteCount")))
    m = 250 if item["mediaType"] == "movie" else 120
    bayesian = (votes * average + m * 6.7) / (votes + m)
    score = (bayesian - 6.7) * 1.15 + min(1.15, 0.28 * log10(1 + votes))
    if average < 6.3:
        score -= 1.2
    return average, votes, score


def _top_picks(ordered, ranked, franchise):
    selected, franchises, anchors, kinds = [], Counter(), Counter(), Counter()
    pending = list(ordered)
    while pending and len(selected) < 20:
        slot = len(selected)
        franchise_cap = 1 if slot < 8 else 2

        def eligible(key):
            _, item, primary, *_ = ranked[key]
            return (all(franchises[group] < franchise_cap for group in franchise(item))
                    and (slot >= 10 or primary is None or anchors[primary] < 2))

        eligible_keys = [key for key in pending if eligible(key)]
        if not eligible_keys:
            break
        key = eligible_keys[0]
        if slot < 12 and kinds[key[0]] >= 7:
            key = next((other for other in eligible_keys if other[0] != key[0]
                        and _quality(ranked[other].item)[0] >= 6.3), key)
        pending.remove(key)
        _, item, primary, *_ = ranked[key]
        selected.append(key)
        kinds[key[0]] += 1
        anchors[primary] += 1
        franchises.update(franchise(item))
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
    excluded.update(identity for identity, _, signal, _ in signals if signal in TIER_WEIGHT)
    excluded.update(media_identity(event) for event in history["entries"]
                    if event.get("source") in ("letterboxd", "trakt", "simkl")
                    and _number(event.get("rating")) > 0)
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
    anchors, disliked, documents = [], [], []
    with ThreadPoolExecutor(max_workers=24) as workers:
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
        if info.get("title"):
            age = max(0, (now - _date(info)).days) if _date(info).year > 1 else 365
            anchor = (abs(weight) / (1 + age / 180), identity, info["title"], signal, traits)
            if weight > 0:
                anchors.append(anchor)
            elif signal == "dislike":
                disliked.append(anchor)
    for key in scores:
        role = key.split(":")[0]
        scores[key] *= FEATURE_WEIGHT[role] * (1 + log((1 + len(documents)) / (1 + counts[key])))
    anchors.sort(key=lambda anchor: anchor[0], reverse=True)

    candidates, related_rows = {}, {}
    sources = defaultdict(dict)
    related_anchors = defaultdict(dict)
    credit_matches = defaultdict(dict)

    def add(items, pool, limit, anchor=None, person=None):
        found = {}
        for rank, item in enumerate(items):
            identity = media_identity(item)
            title = " ".join(str(item.get("title") or "").casefold().split())
            if (not identity[1].isdigit() or identity in excluded or identity in found
                    or (identity[0], title) in excluded_titles):
                continue
            found[identity] = None
            candidates[identity] = {**candidates.get(identity, {}),
                                    **{key: value for key, value in item.items() if value is not None
                                       and key != "creditRoles"}}
            if pool == "related":
                strength = (0.55 + 0.25 * anchor[0]) / (1 + rank / 8)
                related_anchors[identity][anchor[1]] = strength, anchor
            else:
                weight = 0.25
                if person:
                    role, _, person_anchor = person
                    roles = item.get("creditRoles")
                    if role in CREATORS:
                        credited_creator = roles is not None and bool(CREATORS.intersection(roles))
                        if roles is None or credited_creator:
                            weight = 1.1 if person_anchor[3] == "love" else 0.85
                        if credited_creator and person_anchor[3] == "love":
                            credit_matches[identity][person_anchor[1]] = person_anchor
                strength = weight / (1 + rank / (6 if person else 5))
                if strength > sources[identity].get(pool, (0, None))[0]:
                    sources[identity][pool] = strength, person
            if len(found) >= limit:
                break
        return found.keys()

    searchable = [row for row in anchors if row[1][1].isdigit()]
    liked_anchors = _balanced_anchors(searchable, per_kind=4, limit=12)
    negative_anchors = sorted((row for row in disliked if row[1][1].isdigit()),
                              key=lambda row: row[0], reverse=True)[:3]
    people = _people(anchors, scores, names)
    person_credits = getattr(fetcher, "person_credits", None)
    discover = getattr(fetcher, "discover", None)
    trending = getattr(fetcher, "trending", None)
    popular = getattr(fetcher, "popular", None)

    def top_ids(role):
        return [value for key, score in scores.most_common()
                for group, value in [key.split(":", 1)]
                if group == role and score > 0 and value.isdigit()][:1]

    with ThreadPoolExecutor(max_workers=24) as workers:
        neighbors = {row[1]: workers.submit(fetcher.related, row[1][0], int(row[1][1]))
                     for row in [*liked_anchors, *negative_anchors]}
        filmographies = {key: workers.submit(person_credits, int(key)) for key in people
                         if person_credits}
        other_pools = []
        if discover:
            filters = {"genre_ids": top_ids("genre"), "keyword_ids": top_ids("keyword"),
                       "company_ids": top_ids("studio")}
            for kind in KINDS:
                if any(filters.values()):
                    other_pools.append(("discover", 12, workers.submit(discover, kind, **filters)))
                    if filters["keyword_ids"] and (filters["genre_ids"] or filters["company_ids"]):
                        other_pools.append(("discover", 8, workers.submit(
                            discover, kind, keyword_ids=filters["keyword_ids"])))
        for kind in KINDS:
            if trending or popular:
                other_pools.append(("trending" if trending else "popular", 16,
                                    workers.submit(trending or popular, kind)))
        for row in liked_anchors:
            related_rows[row[1]] = add(neighbors[row[1]].result(), "related", 16, anchor=row)
        negative_neighbors = {media_identity(item) for row in negative_anchors
                              for item in neighbors[row[1]].result()[:16]}
        for key, result in filmographies.items():
            person, items = people[key], result.result()
            if person[0] in CREATORS:
                items = sorted(items, key=lambda item: bool(CREATORS.intersection(
                    item.get("creditRoles") or [])), reverse=True)
            add(items, "person", 16, person=person)
        for pool, limit, result in other_pools:
            add(result.result(), pool, limit)

    loved_creators = {}
    for anchor in anchors:
        if anchor[3] == "love":
            for key in anchor[4]:
                if key.split(":")[0] in CREATORS and scores[key] > 0:
                    loved_creators.setdefault(key, anchor)

    def score(identity, item):
        traits = _features(item)
        affinity = sum(scores[key] for key in traits) / sqrt(max(1, len(traits)))
        average, votes, quality = _quality(item)
        pools = sources[identity]
        related = related_anchors[identity]
        creators = [loved_creators[key] for key in traits if key in loved_creators]
        creators += list(credit_matches[identity].values())
        creator = max(creators, key=lambda row: row[0], default=None)
        strong = bool(creator or any(key.startswith("collection:") and scores[key] >= 4
                                     for key in traits))
        consensus = 0
        primary = None
        if related:
            strength, primary = max(related.values(), key=lambda row: row[0])
            consensus = strength + 1.15 * log2(1 + len(related))
        person = pools.get("person", (0, None))[1]
        penalty = 0
        loved_endorsements = sum(row[3] == "love" for _, row in related.values())
        if identity in negative_neighbors and loved_endorsements < 2 and not creator:
            penalty = 1.4
        total = asinh(affinity) + quality + consensus + sum(weight for weight, _ in pools.values()) - penalty
        return total, affinity, average, votes, primary, person, creator, strong

    # Reuse list-level quality and consensus when deciding which details are worth fetching.
    ordered = sorted(candidates, key=lambda key: score(key, candidates[key])[0], reverse=True)
    to_hydrate = {key for kind in KINDS for key in [key for key in ordered if key[0] == kind][:16]}
    to_hydrate.update([key for key in ordered if key not in to_hydrate][:32 - len(to_hydrate)])
    with ThreadPoolExecutor(max_workers=24) as workers:
        keys = [key for key in ordered if key in to_hydrate]
        for key, item in zip(keys, workers.map(lambda key: hydrate(key, candidates[key]), keys)):
            item["title"] = candidates[key].get("title") or item.get("title")
            candidates[key] = item

    ranked = {}
    for identity, item in candidates.items():
        total, affinity, average, votes, primary, person, creator, strong = score(identity, item)
        pools = sources[identity]
        if (average < 5.8 and not strong
                or set(pools) == {"trending"} and primary is None and anchors and affinity <= 0):
            continue
        traits = _features(item)
        director = next((anchor for anchor in anchors
                         if any(key.startswith("director:") and key in anchor[4] and scores[key] > 0
                                for key in traits)), None)
        if primary:
            reason = _related_reason(primary)
        elif director:
            reason = f"Same director as {director[2]}"
        elif creator:
            reason = f"Shares a creator with {creator[2]}"
        elif "trending" in pools:
            reason = "Trending · matches your taste" if affinity > 0 else "Trending this week"
        else:
            labels = list(dict.fromkeys(names[key] for key, value in scores.most_common()
                                        if value > 0 and key in traits and names.get(key)))[:2]
            if labels:
                reason = f"Matches your {' · '.join(labels)} taste"
            elif person and person[1]:
                reason = f"From {person[1]}’s filmography"
            elif "discover" in pools:
                reason = "Found through your taste profile"
            else:
                reason = "Popular with viewers"
        anchor = primary or creator or (person and person[2])
        gem = (average >= 7.5 and 50 <= votes <= 1500
               and (affinity > 0 or primary is not None or creator is not None))
        ranked[identity] = Ranked(total, {**item, "reason": reason}, anchor[1] if anchor else None,
                                  bool(creator), votes >= 35 or strong, gem)

    prefix_collections = defaultdict(set)
    for _, item, *_ in ranked.values():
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

    ordered = sorted(ranked, key=lambda key: ranked[key].score, reverse=True)
    top = _top_picks([key for key in ordered if ranked[key].top_pick], ranked, franchise)
    shelves = [{"title": "Top Picks For You", "items": [ranked[key].item for key in top]}]
    featured = set(top[:6])
    creator_items = _diverse([ranked[key].item for key in ordered
                             if ranked[key].creator_match and key not in featured], franchise, 12)
    if len(creator_items) >= 4:
        shelves.append({"title": "From Creators You Love", "items": creator_items})
        featured.update(media_identity(item) for item in creator_items)

    top_keys = set(top)
    gems = [ranked[key].item for key in ordered if key not in top_keys and ranked[key].gem]

    available = [row for row in liked_anchors if any(key in ranked for key in related_rows[row[1]])]
    because = _balanced_anchors(available, per_kind=1, limit=3)
    # Prefer a second TV anchor when both kinds can contribute.
    if len(because) == 3 and sum(row[1][0] == "movie" for row in because) == 2:
        alternate = next((row for row in available if row[1][0] == "tv" and row not in because), None)
        if alternate:
            last_movie = max(index for index, row in enumerate(because) if row[1][0] == "movie")
            because[last_movie] = alternate
    because_limit = 5 - len(shelves) - bool(gems)
    if because_limit == 2:
        because = _balanced_anchors(because, per_kind=1, limit=2)
    for anchor in because[:because_limit]:
        related = related_rows[anchor[1]]
        fresh = [key for key in ordered if key in related and key not in featured]
        keys = fresh or [key for key in ordered if key in related]
        reason = _related_reason(anchor)
        action = {"love": "Loved", "like": "Liked"}.get(anchor[3], "Watched")
        items = _diverse([{**ranked[key].item, "reason": reason} for key in keys], franchise, 12)
        shelves.append({"title": f"Because You {action} {anchor[2]}", "items": items})
        featured.update(media_identity(item) for item in items)
    if gems:
        shelves.append({"title": "Hidden Gems For You", "items": _diverse(gems, franchise, 12)})
    return {"shelves": shelves, "profile": {
        "genres": dict(genres.most_common()), "decades": dict(decades.most_common()),
        "anchors": [title for _, _, title, _, _ in anchors[:3]],
        "featureScores": dict(scores.most_common()), "signals": dict(behavior),
    }}
