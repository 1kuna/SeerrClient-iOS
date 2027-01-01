import React from 'react';
import { Bookmark, Play } from 'lucide-react';
import { formatSpeed, formatETA } from '../downloadHelpers.mjs';
import ScrollRow from '../components/ScrollRow.jsx';

export default function DiscoverView({
  activeDownloads, onShowDownloads, recommendationShelves, trending, popMovies, popTV, heroIdx, setHeroIdx,
  findJellyfinMatch, isInWatchlist, toggleWatchlist, startPlayback, onSelect,
}) {
  return (
    <>
      {activeDownloads.length > 0 && (
        <div className="glass-card" onClick={onShowDownloads} style={{ padding: 16, marginBottom: 24, cursor: 'pointer', borderColor: 'rgba(59,130,246,0.38)' }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 8 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 700, fontSize: 14 }}>
              <span className="live-dot" /> Downloading: {activeDownloads[0].title}
            </div>
            <div style={{ fontSize: 13, fontWeight: 700, color: '#60a5fa' }}>
              {(activeDownloads[0].progress * 100).toFixed(1)}%
              {formatSpeed(activeDownloads[0].speed) ? ` · ${formatSpeed(activeDownloads[0].speed)}` : ''}
              {formatETA(activeDownloads[0].eta) ? ` · ${formatETA(activeDownloads[0].eta)}` : ''}
            </div>
          </div>
          <div className="progress-track">
            <div className="progress-fill" style={{ width: `${Math.round(activeDownloads[0].progress * 100)}%` }} />
          </div>
        </div>
      )}

      {(() => {
        const featuredList = trending.filter((t) => t.backdropPath).slice(0, 5);
        const hero = featuredList[heroIdx % Math.max(1, featuredList.length)];
        if (!hero) return null;
        const heroMatch = findJellyfinMatch(hero);
        const heroInWL = isInWatchlist(hero);
        const heroYear = (hero.releaseDate || hero.firstAirDate || '').slice(0, 4);
        return (
          <div className="hero-banner">
            <img className="hero-backdrop" src={`https://image.tmdb.org/t/p/w1280${hero.backdropPath}`} alt={hero.title || hero.name} />
            <div className="hero-vignette" />
            <div className="hero-content">
              <div className="hero-eyebrow">Featured</div>
              <div className="hero-title">{hero.title || hero.name}</div>
              <div className="hero-meta">
                {heroYear && <span>{heroYear}</span>}
                <span>{hero.mediaType === 'tv' ? 'TV Show' : 'Movie'}</span>
                {hero.voteAverage ? <span>★ {hero.voteAverage.toFixed(1)}</span> : null}
              </div>
              {hero.overview && <div className="hero-overview">{hero.overview}</div>}
              <div className="hero-actions">
                {heroMatch && heroMatch.Type !== 'Series' ? (
                  <button className="btn-hero-primary" onClick={() => startPlayback(heroMatch)}>
                    <Play size={16} fill="currentColor" /> Play Now
                  </button>
                ) : (
                  <button className="btn-hero-primary" onClick={() => onSelect(hero)}>
                    <Play size={16} fill="currentColor" /> Details &amp; Download
                  </button>
                )}
                <button className="btn-hero-secondary" onClick={() => toggleWatchlist(hero)}>
                  <Bookmark size={15} fill={heroInWL ? 'currentColor' : 'none'} />
                  {heroInWL ? 'In Watchlist' : 'Watchlist'}
                </button>
              </div>
            </div>
            {featuredList.length > 1 && (
              <div className="hero-dots">
                {featuredList.map((f, i) => (
                  <button
                    key={f.id}
                    className={`hero-dot ${i === (heroIdx % featuredList.length) ? 'active' : ''}`}
                    onClick={() => setHeroIdx(i)}
                    aria-label={`Featured ${i + 1}`}
                  />
                ))}
              </div>
            )}
          </div>
        );
      })()}

      {recommendationShelves.map((shelf, index) => (
        <PosterShelf
          key={`${index}-${shelf.title}`}
          title={shelf.title}
          items={shelf.items.map((item) => ({
            ...item,
            id: item.tmdbId,
            releaseDate: item.releaseDate || item.year,
          }))}
          onSelect={onSelect}
        />
      ))}
      <PosterShelf title="Trending Now" items={trending} onSelect={onSelect} />
      <PosterShelf title="Popular Movies" items={popMovies} onSelect={onSelect} />
      <PosterShelf title="Popular TV Shows" items={popTV} onSelect={onSelect} />
    </>
  );
}

function PosterShelf({ title, items, onSelect }) {
  if (!items || items.length === 0) return null;
  return (
    <div>
      <div className="section-header">
        <div className="section-title">{title}</div>
      </div>
      <ScrollRow label={title} itemCount={items.length}>
        {items.map((item) => (
          <div key={`${item.mediaType || 'm'}-${item.id}`} className="poster-card" onClick={() => onSelect(item)}>
            <div className="poster-frame">
              {item.posterPath && <img loading="lazy" decoding="async" src={`https://image.tmdb.org/t/p/w342${item.posterPath}`} alt={item.title || item.name} />}
              <div className="poster-badges">
                {item.mediaInfo?.status === 5 && <span className="badge green">Available</span>}
              </div>
            </div>
            <div className="poster-title">{item.title || item.name}</div>
            {item.reason && <div className="poster-sub poster-reason" title={item.reason}>{item.reason}</div>}
            <div className="poster-sub">{(item.releaseDate || item.firstAirDate || '').slice(0, 4)}</div>
          </div>
        ))}
      </ScrollRow>
    </div>
  );
}
