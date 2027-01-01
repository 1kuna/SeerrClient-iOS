import React, { useCallback, useLayoutEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { ArrowDownCircle, Info, Play, ThumbsDown, Trash2, X } from 'lucide-react';

export default function LibraryView({
  activeJellyfinURL, continueWatching, libMovies, libShows, libFilter, setLibFilter,
  activeDownloads, findSavedPlayNowProgress, startPlayback, openSeries,
  scheduleHoverPrewarm, onShowDownloads, onConfirmDelete,
  canRate, onDetails, onDislike, onRemoveResume, removingDownloadResumes,
}) {
  const [menu, setMenu] = useState(null);
  const closeMenu = useCallback(() => setMenu(null), []);

  function cardActions(play, item, resume = false) {
    return {
      tabIndex: 0,
      onClick: play,
      onContextMenu(event) {
        event.preventDefault();
        const card = event.currentTarget;
        const bounds = card.getBoundingClientRect();
        setMenu({
          x: event.clientX || bounds.left + 10,
          y: event.clientY || bounds.top + 10,
          card,
          item,
          resume,
          play,
        });
      },
      onKeyDown(event) {
        if (event.target !== event.currentTarget) return;
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          play();
        }
      },
    };
  }

  function downloadItem(dl, saved) {
    return {
      Id: 'playnow',
      Name: dl.title,
      tmdbId: dl.tmdbId,
      mediaType: dl.mediaType,
      playNowHash: dl.playNow?.hash,
      savedProgressHash: saved?.hash,
      directHLSURL: dl.playNow?.streamURL,
      durationSeconds: dl.playNow?.durationSeconds,
      handoffResumeSeconds: saved?.positionSeconds > 15 ? saved.positionSeconds : undefined,
    };
  }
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
            if (removingDownloadResumes.has(dl.playNow?.hash)) return null;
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
                  {...cardActions(() => startPlayback(downloadItem(dl, saved)), downloadItem(dl, saved), true)}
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
                  <div key={item.Id} className="cw-card" onMouseEnter={() => scheduleHoverPrewarm(item)} {...cardActions(() => startPlayback(item), item, true)}>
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
                {...cardActions(() => canPlay ? startPlayback(downloadItem(dl, saved)) : onShowDownloads(), downloadItem(dl, saved))}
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
            <div key={item.Id} className="poster-card" onMouseEnter={() => item.Type !== 'Series' && scheduleHoverPrewarm(item)} {...cardActions(() => item.Type === 'Series' ? openSeries(item) : startPlayback(item), item)}>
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
      {menu && (
        <LibraryContextMenu
          menu={menu}
          canRate={canRate(menu.item)}
          onClose={closeMenu}
          onDetails={() => onDetails(menu.item)}
          onDislike={() => onDislike(menu.item)}
          onRemoveResume={() => onRemoveResume(menu.item)}
          onConfirmDelete={() => {
            const item = menu.item.Type === 'Episode'
              ? libShows.find((show) => show.Id === menu.item.SeriesId)
              : menu.item;
            if (item) onConfirmDelete(item);
          }}
          canDelete={menu.item.Id !== 'playnow' && (
            menu.item.Type !== 'Episode' || libShows.some((show) => show.Id === menu.item.SeriesId)
          )}
        />
      )}
    </>
  );
}

function LibraryContextMenu({ menu, canRate, canDelete, onClose, onDetails, onDislike, onRemoveResume, onConfirmDelete }) {
  const menuRef = useRef(null);
  useLayoutEffect(() => {
    const panel = menuRef.current;
    const margin = 8;
    panel.style.left = `${Math.max(margin, Math.min(menu.x, window.innerWidth - panel.offsetWidth - margin))}px`;
    panel.style.top = `${Math.max(margin, Math.min(menu.y, window.innerHeight - panel.offsetHeight - margin))}px`;
    panel.querySelector('button')?.focus({ preventScroll: true });

    function dismissOutside(event) {
      if (!panel.contains(event.target)) onClose();
    }
    document.addEventListener('pointerdown', dismissOutside);
    window.addEventListener('resize', onClose);
    return () => {
      document.removeEventListener('pointerdown', dismissOutside);
      window.removeEventListener('resize', onClose);
    };
  }, [menu, onClose]);

  function handleKey(event) {
    if (event.key === 'Escape' || event.key === 'Tab') {
      event.preventDefault();
      event.stopPropagation();
      menu.card.focus({ preventScroll: true });
      onClose();
      return;
    }
    if (!['ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key)) return;
    event.preventDefault();
    const items = [...menuRef.current.querySelectorAll('button:not(:disabled)')];
    const current = items.indexOf(document.activeElement);
    const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1
      : (current + (event.key === 'ArrowUp' ? -1 : 1) + items.length) % items.length;
    items[next]?.focus();
  }

  function run(action) {
    menu.card.focus({ preventScroll: true });
    onClose();
    action();
  }

  const playLabel = menu.resume ? 'Resume' : menu.item.Type === 'Series' ? 'View Episodes'
    : menu.item.Id === 'playnow' && !menu.item.directHLSURL ? 'View Downloads' : 'Play';

  return createPortal(
    <div ref={menuRef} className="library-context-menu glass-card"
      role="menu" aria-label="Title actions" onKeyDown={handleKey}
      onContextMenu={(event) => event.preventDefault()}>
      <button role="menuitem" onClick={() => run(menu.play)}><Play size={15} /> {playLabel}</button>
      <button role="menuitem" disabled={!canRate} onClick={() => run(onDetails)}><Info size={15} /> View Details &amp; Rate</button>
      <button role="menuitem" disabled={!canRate} onClick={() => run(onDislike)}><ThumbsDown size={15} /> Not for me</button>
      {menu.resume && (
        <button role="menuitem" onClick={() => run(onRemoveResume)}><X size={15} /> Remove from Continue Watching</button>
      )}
      {canDelete && (
        <button role="menuitem" className="library-context-delete" onClick={() => run(onConfirmDelete)}>
          <Trash2 size={15} /> Remove from Library
        </button>
      )}
    </div>,
    document.body,
  );
}
