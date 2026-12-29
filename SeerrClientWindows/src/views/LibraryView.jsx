import React from 'react';
import { ArrowDownCircle, Play, Trash2 } from 'lucide-react';

export default function LibraryView({
  activeJellyfinURL, continueWatching, libMovies, libShows, libFilter, setLibFilter,
  activeDownloads, findSavedPlayNowProgress, startPlayback, openSeries,
  scheduleHoverPrewarm, onShowDownloads, onConfirmDelete,
}) {
  function jellyfinPoster(id, width = 400) {
    if (!activeJellyfinURL) return '';
    return `${activeJellyfinURL}/Items/${id}/Images/Primary?maxWidth=${width}&quality=90`;
  }

  function jellyfinBackdrop(id, width = 800) {
    if (!activeJellyfinURL) return '';
    return `${activeJellyfinURL}/Items/${id}/Images/Backdrop?maxWidth=${width}&quality=85`;
  }

  const displayedLibrary = libFilter === 'movies' ? libMovies : libFilter === 'tv' ? libShows : [...libMovies, ...libShows];

  return (
    <>
      {(() => {
        const libHero = continueWatching[0] || libMovies[0] || libShows[0];
        if (!libHero) return null;
        const pct = Math.round(libHero.UserData?.PlayedPercentage || 0);
        const video = libHero.MediaSources?.[0]?.MediaStreams?.find((s) => s.Type === 'Video');
        const is4K = (video?.Width || 0) >= 3800;
        const isHDR = (video?.VideoRange || '').toLowerCase().includes('hdr');
        const isResuming = pct > 1 && pct < 96;
        return (
          <div
            className="hero-banner"
            style={{ height: 320 }}
            onMouseEnter={() => libHero.Type !== 'Series' && scheduleHoverPrewarm(libHero)}
          >
            <img
              className="hero-backdrop"
              src={jellyfinBackdrop(libHero.SeriesId || libHero.Id)}
              alt={libHero.Name}
              onError={(e) => { e.currentTarget.src = jellyfinPoster(libHero.Id); }}
            />
            <div className="hero-vignette" />
            <div className="hero-content">
              <div className="hero-eyebrow">{isResuming ? `Continue Watching · ${pct}%` : 'In Your Library'}</div>
              <div className="hero-title">{libHero.SeriesName || libHero.Name}</div>
              <div className="hero-meta">
                {libHero.ProductionYear && <span>{libHero.ProductionYear}</span>}
                {is4K && <span className="badge blue">4K</span>}
                {isHDR && <span className="badge gold">HDR</span>}
              </div>
              {libHero.Overview && <div className="hero-overview">{libHero.Overview}</div>}
              <div className="hero-actions">
                <button
                  className="btn-hero-primary"
                  onClick={() => libHero.Type === 'Series' ? openSeries(libHero) : startPlayback(libHero)}
                >
                  <Play size={16} fill="currentColor" /> {isResuming ? 'Resume' : 'Play'}
                </button>
              </div>
            </div>
          </div>
        );
      })()}

      {(() => {
        const activePnContinue = activeDownloads
          .map((dl) => {
            const saved = findSavedPlayNowProgress(dl);
            if (!saved || !(saved.positionSeconds > 15) || !dl.playNow?.readyToStart || !dl.playNow?.streamURL) return null;
            const dur = saved.durationSeconds || dl.playNow?.durationSeconds || 7200;
            const pct = Math.min(99, Math.round((saved.positionSeconds / dur) * 100));
            return { dl, saved, pct };
          })
          .filter(Boolean);
        if (continueWatching.length === 0 && activePnContinue.length === 0) return null;
        return (
          <div style={{ marginBottom: 28 }}>
            <div className="section-header">
              <div className="section-title">Continue Watching</div>
            </div>
            <div className="poster-row">
              {activePnContinue.map(({ dl, saved, pct }) => (
                <div
                  key={`pn-cw-${dl.id}`}
                  className="cw-card"
                  onClick={() => startPlayback({
                    Id: 'playnow',
                    Name: dl.title,
                    tmdbId: dl.tmdbId,
                    playNowHash: dl.playNow?.hash,
                    directHLSURL: dl.playNow.streamURL,
                    durationSeconds: dl.playNow?.durationSeconds,
                    handoffResumeSeconds: saved.positionSeconds,
                  })}
                >
                  <div className="cw-thumb">
                    {dl.backdropPath || dl.posterPath ? (
                      <img src={`https://image.tmdb.org/t/p/w780${dl.backdropPath || dl.posterPath}`} alt={dl.title} />
                    ) : null}
                    <div className="poster-badges">
                      <span className="badge green">Downloading {Math.round(dl.progress * 100)}%</span>
                    </div>
                    <div style={{ position: 'absolute', bottom: 8, left: 10, right: 10 }}>
                      <div className="progress-track">
                        <div className="progress-fill" style={{ width: `${pct}%` }} />
                      </div>
                    </div>
                  </div>
                  <div className="poster-title">{dl.title}</div>
                  <div className="poster-sub">{pct}% watched · Play Now</div>
                </div>
              ))}
              {continueWatching.map((item) => {
                const pct = item.UserData?.PlayedPercentage || 0;
                return (
                  <div key={item.Id} className="cw-card" onMouseEnter={() => scheduleHoverPrewarm(item)} onClick={() => startPlayback(item)}>
                    <div className="cw-thumb">
                      <img src={jellyfinBackdrop(item.SeriesId || item.Id)} alt={item.Name} onError={(e) => { e.currentTarget.src = jellyfinPoster(item.Id); }} />
                      <div style={{ position: 'absolute', bottom: 8, left: 10, right: 10 }}>
                        <div className="progress-track">
                          <div className="progress-fill" style={{ width: `${Math.min(100, Math.round(pct))}%` }} />
                        </div>
                      </div>
                    </div>
                    <div className="poster-title">{item.SeriesName || item.Name}</div>
                    <div className="poster-sub">{item.SeriesName ? item.Name : `${Math.round(pct)}% watched`}</div>
                  </div>
                );
              })}
            </div>
          </div>
        );
      })()}

      <div className="section-header">
        <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
          <div className="section-title">Your Library</div>
          <div style={{ display: 'flex', gap: 6 }}>
            {[['all', 'All'], ['movies', 'Movies'], ['tv', 'TV Shows']].map(([id, label]) => (
              <button key={id} className={libFilter === id ? 'btn-primary' : 'btn-secondary'} style={{ padding: '5px 12px', fontSize: 12 }} onClick={() => setLibFilter(id)}>
                {label}
              </button>
            ))}
          </div>
        </div>
      </div>

      <div className="poster-grid">
        {activeDownloads
          .filter((dl) => {
            if (libFilter === 'movies' && dl.mediaType === 'tv') return false;
            if (libFilter === 'tv' && dl.mediaType !== 'tv') return false;
            const dlTmdb = dl.tmdbId ? String(dl.tmdbId) : '';
            return !displayedLibrary.some((m) => dlTmdb && String(m.ProviderIds?.Tmdb || m.ProviderIds?.tmdb || '') === dlTmdb);
          })
          .map((dl) => {
            const pn = dl.playNow;
            const canPlay = !!(pn?.readyToStart && pn.streamURL);
            const saved = findSavedPlayNowProgress(dl);
            return (
              <div
                key={`lib-dl-${dl.id}`}
                className="poster-card"
                onClick={() => {
                  if (canPlay) {
                    startPlayback({
                      Id: 'playnow',
                      Name: dl.title,
                      tmdbId: dl.tmdbId,
                      playNowHash: pn.hash,
                      directHLSURL: pn.streamURL,
                      durationSeconds: pn.durationSeconds,
                      handoffResumeSeconds: saved?.positionSeconds > 15 ? saved.positionSeconds : undefined,
                    });
                  } else {
                    onShowDownloads();
                  }
                }}
              >
                <div className="poster-frame">
                  {dl.posterPath ? (
                    <img src={`https://image.tmdb.org/t/p/w342${dl.posterPath}`} alt={dl.title} style={{ opacity: canPlay ? 0.92 : 0.65 }} />
                  ) : (
                    <div style={{ width: '100%', height: '100%', display: 'flex', alignItems: 'center', justifyContent: 'center', color: 'var(--muted)' }}>
                      <ArrowDownCircle size={32} />
                    </div>
                  )}
                  <div className="poster-badges">
                    <span className={`badge ${canPlay ? 'green' : 'blue'}`}>
                      {canPlay ? 'Play Now' : `${Math.round(dl.progress * 100)}%`}
                    </span>
                  </div>
                  <div style={{ position: 'absolute', bottom: 8, left: 8, right: 8 }}>
                    <div className="progress-track">
                      <div
                        className="progress-fill"
                        style={{
                          width: `${Math.max(4, Math.round(dl.progress * 100))}%`,
                          background: canPlay ? 'linear-gradient(90deg, #16a34a, #4ade80)' : undefined,
                        }}
                      />
                    </div>
                  </div>
                </div>
                <div className="poster-title">{dl.title}</div>
                <div className="poster-sub">
                  {canPlay
                    ? (saved?.positionSeconds > 15 ? `Downloading ${Math.round(dl.progress * 100)}% · Resume` : `Downloading ${Math.round(dl.progress * 100)}% · Ready`)
                    : `Downloading ${Math.round(dl.progress * 100)}%`}
                </div>
              </div>
            );
          })}
        {displayedLibrary.map((item) => {
          const video = item.MediaSources?.[0]?.MediaStreams?.find((s) => s.Type === 'Video');
          const is4K = (video?.Width || 0) >= 3800;
          const isHDR = (video?.VideoRange || '').toLowerCase().includes('hdr');
          return (
            <div key={item.Id} className="poster-card" onMouseEnter={() => item.Type !== 'Series' && scheduleHoverPrewarm(item)} onClick={() => item.Type === 'Series' ? openSeries(item) : startPlayback(item)}>
              <div className="poster-frame">
                <img src={jellyfinPoster(item.Id)} alt={item.Name} />
                <button
                  className="poster-trash-btn"
                  title={`Remove ${item.Name} from Library`}
                  onClick={(e) => {
                    e.stopPropagation();
                    onConfirmDelete(item);
                  }}
                >
                  <Trash2 size={13} />
                </button>
                <div className="poster-badges">
                  {is4K && <span className="badge blue">4K</span>}
                  {isHDR && <span className="badge gold">HDR</span>}
                </div>
              </div>
              <div className="poster-title">{item.Name}</div>
              <div className="poster-sub">{item.ProductionYear || (item.Type === 'Series' ? 'TV Series' : '')}</div>
            </div>
          );
        })}
      </div>
    </>
  );
}
