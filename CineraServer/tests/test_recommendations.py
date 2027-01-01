import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server.db import Store
from cinera_server.recommendations import recommend

NOW = datetime(2026, 12, 31, tzinfo=timezone.utc)


def movie(media_id, title, **extra):
    return {"tmdbId": media_id, "title": title, "mediaType": "movie", **extra}


class Fetcher:
    def __init__(self, details=(), related=None, credits=None, discovery=None, trending=None):
        self.details = {(item["mediaType"], item["tmdbId"]): item for item in details}
        self.relations = related or {}
        self.credits = credits or {}
        self.discovery = discovery or {}
        self.trends = trending or {}
        self.related_calls = []
        self.credit_calls = []
        self.discovery_calls = []

    def metadata(self, kind, media_id):
        return self.details.get((kind, media_id), {})

    def related(self, kind, media_id):
        self.related_calls.append((kind, media_id))
        return self.relations.get(media_id, [])

    def person_credits(self, person_id):
        self.credit_calls.append(person_id)
        return self.credits.get(person_id, [])

    def discover(self, kind, **filters):
        self.discovery_calls.append((kind, filters))
        return self.discovery.get(kind, [])

    def trending(self, kind):
        return self.trends.get(kind, [])


class RecommendationV2Tests(unittest.TestCase):
    def setUp(self):
        with_dir = tempfile.TemporaryDirectory()
        self.addCleanup(with_dir.cleanup)
        self.store = Store(Path(with_dir.name) / "cinera.db")

    def rate(self, item, tier):
        self.store.rate(item["mediaType"], str(item["tmdbId"]), item["title"], tier)

    def test_shared_franchise_taste_outweighs_disliked_titles_unique_traits(self):
        titles = [movie(1, "Star Wars: Original"), movie(2, "Star Wars: Sequel"),
                  movie(3, "Star Wars: Finale"), movie(4, "Star Wars: Prequel",
                        directors=[{"id": 77, "name": "Director"}],
                        writers=[{"id": 78, "name": "Writer"}],
                        keywords=[{"id": 79, "name": "Micro-genre"}],
                        cast=[{"id": 80, "name": "Actor"}])]
        for item in titles:
            item.update(collectionId=50, collectionName="Star Wars", genreIds=[878], genres=["Sci-Fi"])
            self.rate(item, "dislike" if item["tmdbId"] == 4 else "love")
        fetcher = Fetcher(titles, related={1: [titles[3], movie(5, "Related adventure")],
                                           4: [movie(6, "Negative anchor result")]})
        result = recommend(self.store, fetcher, now=NOW)
        profile = result["profile"]
        self.assertGreater(profile["genres"]["Sci-Fi"], 0)
        self.assertGreater(profile["featureScores"]["collection:50"], 0)
        for trait in ("director:77", "writer:78", "keyword:79", "cast:80"):
            self.assertLess(profile["featureScores"][trait], 0)
        self.assertNotIn(("movie", 4), fetcher.related_calls)
        self.assertNotIn(77, fetcher.credit_calls)
        self.assertNotIn("Because You Watched Star Wars: Prequel",
                         [shelf["title"] for shelf in result["shelves"]])
        for shelf in result["shelves"]:
            self.assertFalse({4, 6} & {item["tmdbId"] for item in shelf["items"]})
            self.assertTrue(all(item["reason"] for item in shelf["items"]))

    def test_implicit_signals_age_resume_rewatch_and_binge(self):
        def watch(media_id, day, *, percent=100, episode=None, repeat_hour=None):
            source = "watched_complete" if percent >= 85 else "watch_progress"
            stamp = f"2026-12-{day:02d}T{repeat_hour or '06'}:00:00+00:00"
            event = movie(media_id, f"Title {media_id}", source=source, watchedPercent=percent,
                          ts=stamp, keywords=[{"id": media_id, "name": f"Keyword {media_id}"}])
            if episode is not None:
                event.update(mediaType="tv", seasonNumber=1, episodeNumber=episode)
            self.store.record(event)

        watch(1, 20, percent=35)
        watch(2, 20)
        watch(2, 22)
        for episode in (1, 2, 3):
            watch(3, 24 + episode, episode=episode)
        watch(4, 20, percent=10, episode=1)
        watch(5, 20, percent=35)
        watch(5, 22, percent=65)
        watch(6, 28, percent=35)
        watch(7, 28)
        watch(7, 29)  # Exactly 24 hours.
        watch(8, 20, percent=35)
        self.rate(movie(8, "Title 8"), "love")

        fetcher = Fetcher()
        profile = recommend(self.store, fetcher, now=NOW)["profile"]
        self.assertEqual(profile["signals"], {"rewatch": 1, "binge": 1, "love": 1,
                                              "abandoned": 1, "stalled": 1, "completed": 1})
        self.assertEqual(set(profile["anchors"]), {"Title 2", "Title 3", "Title 8"})
        for negative in (1, 4, 5, 6):
            self.assertNotIn(negative, [media_id for _, media_id in fetcher.related_calls])
        self.assertLess(profile["featureScores"]["keyword:1"], 0)
        self.assertLess(profile["featureScores"]["keyword:4"], 0)

    def test_numeric_rating_priority_and_watchlist_has_no_taste_signal(self):
        for media_id, provider, rating in [(1, "letterboxd", 8.5), (2, "trakt", 5.5),
                                           (3, "simkl", 4.5), (4, "trakt", 5.0),
                                           (5, "watchlist", 10)]:
            self.store.record(movie(media_id, f"Imported {media_id}", source=provider,
                                    rating=rating, ts="2026-12-28", completed=False))
        self.rate(movie(1, "Imported 1"), "dislike")
        fetcher = Fetcher()
        profile = recommend(self.store, fetcher, now=NOW)["profile"]
        self.assertEqual(profile["signals"], {"dislike": 2, "like": 1})
        self.assertEqual(fetcher.related_calls, [("movie", 2)])
        self.rate(movie(1, "Imported 1"), None)
        profile = recommend(self.store, Fetcher(), now=NOW)["profile"]
        self.assertEqual(profile["signals"], {"love": 1, "dislike": 1, "like": 1})

    def test_four_pools_exclusions_and_explanations(self):
        director = {"id": 10, "name": "Director"}
        sci_fi = {"genreIds": [878], "genres": ["Sci-Fi"]}
        anchor = movie(1, "Favorite", directors=[director], **sci_fi)
        self.rate(anchor, "love")
        self.store.record(movie(8, "Watched", completed=True))
        related = movie(2, "Related")
        credits = movie(3, "Filmography", directors=[director])
        discovery = movie(4, "Discovery", **sci_fi)
        trending = movie(5, "Trending", **sci_fi)
        fetcher = Fetcher([anchor, credits], related={1: [related, movie(7, "In library"),
                                                           movie(8, "Watched")]},
                          credits={10: [credits]}, discovery={"movie": [discovery]},
                          trending={"movie": [trending, movie(6, "Unrelated")]})
        result = recommend(self.store, fetcher, ["movie-7"], now=NOW)
        reasons = {item["tmdbId"]: item["reason"] for item in result["shelves"][0]["items"]}
        self.assertEqual(reasons, {2: "Because you loved Favorite", 3: "Same director as Favorite",
                                   4: "Matches your Sci-Fi taste", 5: "Trending · matches your taste"})
        self.assertIn(("movie", {"genre_ids": ["878"], "keyword_ids": [], "company_ids": []}),
                      fetcher.discovery_calls)

    def test_quality_floor_and_franchise_diversity(self):
        anchor = movie(1, "Favorite", collectionId=50)
        self.rate(anchor, "love")
        clones = [movie(index, f"Saga: Part {index}", collectionId=50, voteAverage=8, voteCount=400)
                  for index in range(2, 7)]
        others = [movie(index, f"Film {word}", voteAverage=8, voteCount=400)
                  for index, word in enumerate(("Alpha", "Beta", "Gamma", "Delta", "Epsilon"), 11)]
        low = movie(20, "Low-rated clone", voteAverage=4, voteCount=400)
        fetcher = Fetcher([anchor, *clones], related={1: [*clones, *others, low]})
        result = recommend(self.store, fetcher, now=NOW)
        for shelf in result["shelves"]:
            items = shelf["items"]
            self.assertEqual(sum(item.get("collectionId") == 50 for item in items), 2)
            self.assertNotIn(20, [item["tmdbId"] for item in items])
        self.assertEqual(sum(item.get("collectionId") == 50
                             for item in result["shelves"][0]["items"][:6]), 1)

    def test_franchise_prefix_cap_without_collection_metadata(self):
        self.rate(movie(1, "Favorite"), "love")
        results = [movie(index, f"Saga: Installment {index}") for index in range(2, 6)]
        fetcher = Fetcher(related={1: results})
        top, related = recommend(self.store, fetcher, now=NOW)["shelves"]
        self.assertEqual(len(top["items"]), 1)
        self.assertEqual(len(related["items"]), 2)

    def test_loved_and_liked_titles_are_excluded_from_recommendations(self):
        loved = movie(10, "Project Hail Mary", genreIds=[878], genres=["Sci-Fi"])
        liked = movie(11, "Arrival", genreIds=[878], genres=["Sci-Fi"])
        unseen = movie(12, "The Expanse", genreIds=[878], genres=["Sci-Fi"])
        self.rate(loved, "love")
        self.rate(liked, "like")
        fetcher = Fetcher(
            [loved, liked, unseen],
            related={10: [loved, liked, unseen], 11: [loved, liked, unseen]},
            trending={"movie": [loved, liked, unseen]},
        )
        result = recommend(self.store, fetcher, now=NOW)
        for shelf in result["shelves"]:
            ids = {item["tmdbId"] for item in shelf["items"]}
            self.assertNotIn(10, ids)
            self.assertNotIn(11, ids)
            self.assertIn(12, ids)
