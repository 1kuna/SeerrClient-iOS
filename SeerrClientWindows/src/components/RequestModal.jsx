// src/components/RequestModal.jsx
// Clean Apple TV-style Movie/TV detail view with one-tap download (using Settings preset),
// TV season/episode picker, Watchlist, and Mark as Watched.

import React, { useEffect, useState } from 'react';
import { X, Play, Download, Loader2, Bookmark, AlertTriangle, Check, ThumbsDown, ThumbsUp, Heart } from 'lucide-react';
import ScrollRow from './ScrollRow.jsx';

const ratingTiers = [
  { tier: 'dislike', label: 'Not for me', Icon: ThumbsDown },
  { tier: 'like', label: 'Liked', Icon: ThumbsUp },
  { tier: 'love', label: 'Loved', Icon: Heart },
];

function isTheaterOnlyMovie(det) {
  if (!det || det.numberOfSeasons != null) return false;
  const now = Date.now();
  const rels = det.releases?.results || [];
  let hasPastDigitalOrPhysical = false;
  for (const country of rels) {
    for (const rd of country.release_dates || []) {
      if ((rd.type === 4 || rd.type === 5) && rd.release_date) {
        if (Date.parse(rd.release_date) <= now) {
          hasPastDigitalOrPhysical = true;
          break;
        }
      }
    }
    if (hasPastDigitalOrPhysical) break;
  }
  if (hasPastDigitalOrPhysical) return false;
  if (!det.releaseDate) return true;
  const ageDays = (now - Date.parse(det.releaseDate)) / 86400000;
  return ageDays < 90;
}

export default function RequestModal({ item, jellyfinMatch, profiles, inWatchlist, onToggleWatchlist, isWatched, onToggleWatched, rating, onRate, onPlay, onRequested, onSelectSimilar, onClose }) {
  const isTV = item.mediaType === 'tv' || (!item.title && !!item.name);
  const preset = localStorage.getItem('cinera_quality_preset') || '4k_compact';
  const [details, setDetails] = useState(null);
  const [similar, setSimilar] = useState([]);
  const [tvMode, setTvMode] = useState('all'); // 'all' | 'seasons' | 'episodes'
  const [selectedSeasons, setSelectedSeasons] = useState([]);
  const [activeEpSeason, setActiveEpSeason] = useState(1);
  const [seasonEpisodesMap, setSeasonEpisodesMap] = useState({});
  const [loadingEpisodes, setLoadingEpisodes] = useState(false);
  const [selectedEpisodes, setSelectedEpisodes] = useState(() => new Set()); // 'S:E'
  const [submitting, setSubmitting] = useState(false);
  const [wlBusy, setWlBusy] = useState(false);
  const [watchedBusy, setWatchedBusy] = useState(false);
  const [savingRating, setSavingRating] = useState(false);
  const [ratingFailed, setRatingFailed] = useState(false);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState(false);

  useEffect(() => {
    let cancelled = false;
    const kind = isTV ? 'tv' : 'movie';
    setSimilar([]);
    window.kunaAPI.seerr({ path: `/api/v1/${kind}/${item.id}` })
      .then((d) => {
        if (cancelled) return;
        setDetails(d);
        if (isTV && d.seasons) {
          const nums = d.seasons.map((s) => s.seasonNumber).filter((n) => n > 0);
          setSelectedSeasons(nums);
          if (nums.length > 0) setActiveEpSeason(nums[0]);
        }
      })
      .catch(() => {});

    Promise.all([
      window.kunaAPI.seerr({ path: `/api/v1/${kind}/${item.id}/recommendations` }).catch(() => ({ results: [] })),
      window.kunaAPI.seerr({ path: `/api/v1/${kind}/${item.id}/similar` }).catch(() => ({ results: [] })),
    ]).then(([recRes, simRes]) => {
      if (cancelled) return;
      const seen = new Set([Number(item.id)]);
      const merged = [];
      for (const entry of [...(recRes?.results || []), ...(simRes?.results || [])]) {
        const entryId = Number(entry?.id);
        if (!entryId || seen.has(entryId)) continue;
        seen.add(entryId);
        merged.push({ ...entry, mediaType: entry.mediaType || kind });
        if (merged.length >= 18) break;
      }
      setSimilar(merged);
    });

    return () => { cancelled = true; };
  }, [item.id, isTV]);

  useEffect(() => {
    if (!isTV || tvMode !== 'episodes' || !activeEpSeason) return;
    if (seasonEpisodesMap[activeEpSeason]) return;
    setLoadingEpisodes(true);
    window.kunaAPI.seerr({ path: `/api/v1/tv/${item.id}/season/${activeEpSeason}` })
      .then((d) => {
        setSeasonEpisodesMap((prev) => ({ ...prev, [activeEpSeason]: d.episodes || [] }));
      })
      .catch(() => {})
      .finally(() => setLoadingEpisodes(false));
  }, [isTV, tvMode, activeEpSeason, item.id, seasonEpisodesMap]);

  function resolveProfileId() {
    if (!profiles?.length) return undefined;
    const find = (fn) => profiles.find((p) => fn((p.name || '').toLowerCase()))?.id;
    if (preset === '4k_compact') return find((n) => n.includes('4k compact') || n.includes('compact'));
    if (preset === '1080p') return find((n) => n === 'hd-1080p') ?? find((n) => n.includes('1080'));
    if (preset === '4k_full') return find((n) => n === 'ultra-hd') ?? find((n) => n.includes('ultra'));
    return undefined;
  }

  async function handleRequest() {
    if (submitting || success) return;
    setSubmitting(true);
    setError('');
    try {
      const pid = resolveProfileId();
      const requested = {
        tmdbId: item.id,
        mediaType: isTV ? 'tv' : 'movie',
        title: item.title || item.name || '',
        posterPath: item.posterPath,
      };
      if (isTV && tvMode === 'episodes') {
        const episodes = Array.from(selectedEpisodes).map((k) => {
          const [s, e] = k.split(':').map(Number);
          return { seasonNumber: s, episodeNumber: e };
        });
        const payload = {
          posterPath: item.posterPath,
          tmdbId: item.id,
          tvdbId: details?.externalIds?.tvdbId || null,
          title: item.title || item.name || '',
          profileId: pid,
          episodes,
        };
        const result = await window.kunaAPI.downloadShow(payload);
        if (result.unsupported) await window.kunaAPI.downloadEpisodes(payload);
        setSuccess(true);
        onRequested?.({ ...requested, episodes });
        return;
      }
      const body = {
        mediaType: isTV ? 'tv' : 'movie',
        mediaId: item.id,
        is4k: false,
      };
      if (pid != null) body.profileId = pid;
      if (isTV) {
        body.seasons = tvMode === 'all' ? 'all' : selectedSeasons;
        if (details?.externalIds?.tvdbId) body.tvdbId = details.externalIds.tvdbId;
      }
      const queue = isTV && await window.kunaAPI.downloadShow({
        ...requested, tvdbId: body.tvdbId, profileId: pid,
        ...(tvMode === 'all' ? { mode: 'all' } : { seasons: selectedSeasons }),
      });
      if (!isTV || queue.unsupported) {
        await window.kunaAPI.seerr({ method: 'POST', path: '/api/v1/request', body });
      }
      setSuccess(true);
      onRequested?.(requested);
    } catch (err) {
      setError(err.message || 'Download request failed');
    } finally {
      setSubmitting(false);
    }
  }

  const backdrop = item.backdropPath ? `https://image.tmdb.org/t/p/w1280${item.backdropPath}` : null;
  const poster = item.posterPath ? `https://image.tmdb.org/t/p/w342${item.posterPath}` : null;
  const title = item.title || item.name || 'Untitled';
  const year = (item.releaseDate || item.firstAirDate || '').slice(0, 4);
  const seasonList = (details?.seasons || []).filter((s) => s.seasonNumber > 0);

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-panel" onClick={(e) => e.stopPropagation()}>
        <div style={{ position: 'relative', height: 220, background: '#111827', overflow: 'hidden' }}>
          {backdrop && (
            <img src={backdrop} alt="" style={{ width: '100%', height: '100%', objectFit: 'cover', opacity: 0.55 }} />
          )}
          <div style={{ position: 'absolute', inset: 0, background: 'linear-gradient(to top, rgba(15,21,35,1), transparent)' }} />
          <button
            className="btn-secondary"
            style={{ position: 'absolute', top: 14, right: 14, padding: 8, borderRadius: '50%' }}
            onClick={onClose}
          >
            <X size={16} />
          </button>
          <div style={{ position: 'absolute', bottom: 16, left: 24, right: 24, display: 'flex', gap: 18, alignItems: 'flex-end' }}>
            {poster && (
              <img src={poster} alt={title} style={{ width: 96, height: 144, borderRadius: 12, objectFit: 'cover', border: '1px solid rgba(255,255,255,0.2)', boxShadow: '0 10px 28px rgba(0,0,0,0.5)' }} />
            )}
            <div style={{ flex: 1, minWidth: 0 }}>
              <div style={{ fontSize: 24, fontWeight: 800, lineHeight: 1.15 }}>{title}</div>
              <div style={{ fontSize: 13, color: 'var(--muted)', marginTop: 6 }}>
                {year}{year ? ' · ' : ''}{isTV ? 'TV Show' : 'Movie'}
                {item.voteAverage ? ` · ★ ${item.voteAverage.toFixed(1)}` : ''}
              </div>
            </div>
          </div>
        </div>

        <div style={{ padding: 24, display: 'flex', flexDirection: 'column', gap: 18 }}>
          {item.overview && (
            <p style={{ fontSize: 13.5, lineHeight: 1.55, color: 'var(--muted)' }}>{item.overview}</p>
          )}

          <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
            {jellyfinMatch && jellyfinMatch.Type !== 'Series' && (
              <button className="btn-primary" style={{ flex: 1, background: 'linear-gradient(135deg, #16a34a, #22c55e)', borderColor: 'rgba(74,222,128,0.5)' }} onClick={() => onPlay(jellyfinMatch)}>
                <Play size={16} fill="white" /> {jellyfinMatch.UserData?.PlaybackPositionTicks > 150000000 ? 'Resume' : 'Play'}
              </button>
            )}
            {!jellyfinMatch && !isTV && !success && (
              <button
                className="btn-primary"
                style={{ flex: 1 }}
                disabled={submitting}
                onClick={handleRequest}
              >
                {submitting ? <Loader2 size={16} className="spin" /> : <Download size={16} />}
                {submitting ? 'Downloading…' : 'Add to Library'}
              </button>
            )}
            {onToggleWatchlist && (
              <button
                className={inWatchlist ? 'btn-primary' : 'btn-secondary'}
                style={{
                  padding: '10px 14px',
                  ...(inWatchlist ? { background: 'rgba(229,184,92,0.22)', borderColor: 'rgba(229,184,92,0.5)', color: '#f5d994' } : {}),
                }}
                disabled={wlBusy}
                onClick={async () => {
                  setWlBusy(true);
                  try { await onToggleWatchlist(item); } finally { setWlBusy(false); }
                }}
              >
                <Bookmark size={15} fill={inWatchlist ? 'currentColor' : 'none'} />
                {inWatchlist ? 'In Watchlist' : 'Watchlist'}
              </button>
            )}
            {onToggleWatched && (
              <button
                className={isWatched ? 'btn-primary' : 'btn-secondary'}
                style={{
                  padding: '10px 14px',
                  ...(isWatched ? { background: 'rgba(229,184,92,0.22)', borderColor: 'rgba(229,184,92,0.5)', color: '#f5d994' } : {}),
                }}
                disabled={watchedBusy}
                onClick={async () => {
                  setWatchedBusy(true);
                  try { await onToggleWatched(item, jellyfinMatch?.Id || null); } finally { setWatchedBusy(false); }
                }}
              >
                <Check size={15} />
                {isWatched ? 'Watched' : 'Mark Watched'}
              </button>
            )}
          </div>

          {onRate && (
            <div>
              <div className="rating-control" role="group" aria-label="Rating">
                {ratingTiers.map(({ tier, label, Icon }) => (
                  <button
                    key={tier}
                    type="button"
                    className="btn-secondary rating-button"
                    data-tier={tier}
                    aria-pressed={rating === tier}
                    aria-disabled={savingRating}
                    onClick={async () => {
                      if (savingRating) return;
                      setSavingRating(true);
                      setRatingFailed(false);
                      try {
                        setRatingFailed(!(await onRate(item, tier)));
                      } finally {
                        setSavingRating(false);
                      }
                    }}
                  >
                    <Icon size={15} fill={rating === tier ? 'currentColor' : 'none'} />
                    {label}
                  </button>
                ))}
              </div>
              {ratingFailed && <div className="rating-error" role="status">Couldn’t save rating. Try again.</div>}
            </div>
          )}

          {!isTV && isTheaterOnlyMovie(details) && (
            <div
              className="glass-card"
              style={{
                padding: '12px 14px',
                display: 'flex',
                alignItems: 'flex-start',
                gap: 10,
                background: 'rgba(245, 158, 11, 0.12)',
                borderColor: 'rgba(245, 158, 11, 0.42)',
              }}
            >
              <AlertTriangle size={18} color="#fbbf24" style={{ flexShrink: 0, marginTop: 1 }} />
              <div style={{ fontSize: 12.5, lineHeight: 1.45, color: '#fde68a' }}>
                <strong>Not out digitally yet.</strong> Still in theaters only. Save it to your <strong>Watchlist</strong> for later, or add it now to download automatically as soon as it’s available in HD.
              </div>
            </div>
          )}

          {error && <div style={{ color: '#f87171', fontSize: 13 }}>{error}</div>}

          {!success ? (
            isTV && seasonList.length > 0 && (
              <div className="glass-card" style={{ padding: 16, display: 'flex', flexDirection: 'column', gap: 12 }}>
                <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                  <div style={{ display: 'flex', gap: 8 }}>
                    <button className={tvMode === 'all' ? 'btn-primary' : 'btn-secondary'} style={{ flex: 1, padding: '7px 10px', fontSize: 12.5 }} onClick={() => setTvMode('all')}>
                      All Seasons ({seasonList.length})
                    </button>
                    <button className={tvMode === 'seasons' ? 'btn-primary' : 'btn-secondary'} style={{ flex: 1, padding: '7px 10px', fontSize: 12.5 }} onClick={() => setTvMode('seasons')}>
                      Pick Seasons
                    </button>
                    <button className={tvMode === 'episodes' ? 'btn-primary' : 'btn-secondary'} style={{ flex: 1, padding: '7px 10px', fontSize: 12.5 }} onClick={() => setTvMode('episodes')}>
                      Pick Episodes
                    </button>
                  </div>
                  {tvMode === 'seasons' && (
                    <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
                      {seasonList.map((s) => {
                        const active = selectedSeasons.includes(s.seasonNumber);
                        return (
                          <button
                            key={s.seasonNumber}
                            className={active ? 'btn-primary' : 'btn-secondary'}
                            style={{ padding: '5px 12px', fontSize: 12 }}
                            onClick={() =>
                              setSelectedSeasons((prev) =>
                                active ? prev.filter((n) => n !== s.seasonNumber) : [...prev, s.seasonNumber].sort((a, b) => a - b)
                              )
                            }
                          >
                            Season {s.seasonNumber}
                          </button>
                        );
                      })}
                    </div>
                  )}
                  {tvMode === 'episodes' && (
                    <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                        {seasonList.map((s) => (
                          <button
                            key={s.seasonNumber}
                            className={activeEpSeason === s.seasonNumber ? 'btn-primary' : 'btn-secondary'}
                            style={{ padding: '4px 10px', fontSize: 12 }}
                            onClick={() => setActiveEpSeason(s.seasonNumber)}
                          >
                            Season {s.seasonNumber}
                          </button>
                        ))}
                      </div>
                      <div style={{ maxHeight: 210, overflowY: 'auto', display: 'flex', flexDirection: 'column', gap: 6, paddingRight: 4 }}>
                        {loadingEpisodes ? (
                          <div style={{ fontSize: 12.5, color: 'var(--muted)', padding: '12px 0' }}>Loading Season {activeEpSeason} episodes…</div>
                        ) : (seasonEpisodesMap[activeEpSeason] || []).map((ep) => {
                          const epKey = `${activeEpSeason}:${ep.episodeNumber}`;
                          const checked = selectedEpisodes.has(epKey);
                          return (
                            <label
                              key={epKey}
                              style={{
                                display: 'flex',
                                alignItems: 'center',
                                gap: 10,
                                padding: '7px 10px',
                                borderRadius: 10,
                                background: checked ? 'rgba(229, 184, 92, 0.14)' : 'rgba(255,255,255,0.04)',
                                border: `1px solid ${checked ? 'rgba(229, 184, 92, 0.45)' : 'rgba(255,255,255,0.08)'}`,
                                cursor: 'pointer',
                                fontSize: 12.5,
                              }}
                            >
                              <input
                                type="checkbox"
                                checked={checked}
                                onChange={() => {
                                  setSelectedEpisodes((prev) => {
                                    const next = new Set(prev);
                                    if (next.has(epKey)) next.delete(epKey);
                                    else next.add(epKey);
                                    return next;
                                  });
                                }}
                              />
                              <span style={{ fontWeight: 700, color: '#f5d994', minWidth: 34 }}>E{String(ep.episodeNumber).padStart(2, '0')}</span>
                              <span style={{ flex: 1, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{ep.name || `Episode ${ep.episodeNumber}`}</span>
                            </label>
                          );
                        })}
                      </div>
                    </div>
                  )}
                </div>

                <button
                  className="btn-primary"
                  disabled={
                    submitting ||
                    (tvMode === 'seasons' && selectedSeasons.length === 0) ||
                    (tvMode === 'episodes' && selectedEpisodes.size === 0)
                  }
                  onClick={handleRequest}
                >
                  {submitting ? <Loader2 size={16} className="spin" /> : <Download size={16} />}
                  {submitting
                    ? 'Downloading…'
                    : tvMode === 'episodes'
                      ? `Download ${selectedEpisodes.size} Episode${selectedEpisodes.size === 1 ? '' : 's'}`
                      : 'Add Show to Library'}
                </button>
              </div>
            )
          ) : (
            <button disabled className="btn-primary"><Loader2 size={16} className="spin" /> Downloading…</button>
          )}

          {similar.length > 0 && (
            <div className="similar-section">
              <div className="similar-title">{isTV ? 'Similar Shows' : 'Similar Movies'}</div>
              <ScrollRow label={isTV ? 'Similar Shows' : 'Similar Movies'} itemCount={similar.length} arrowTop={88}>
                {similar.map((sim) => (
                  <div
                    key={`${sim.mediaType || (isTV ? 'tv' : 'movie')}-${sim.id}`}
                    className="poster-card poster-card-compact"
                    onClick={() => onSelectSimilar?.(sim)}
                  >
                    <div className="poster-frame">
                      {sim.posterPath && (
                        <img
                          loading="lazy"
                          decoding="async"
                          src={`https://image.tmdb.org/t/p/w342${sim.posterPath}`}
                          alt={sim.title || sim.name}
                        />
                      )}
                      <div className="poster-badges">
                        {sim.mediaInfo?.status === 5 && <span className="badge green">Available</span>}
                      </div>
                    </div>
                    <div className="poster-title">{sim.title || sim.name}</div>
                    <div className="poster-sub">{(sim.releaseDate || sim.firstAirDate || '').slice(0, 4)}</div>
                  </div>
                ))}
              </ScrollRow>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
