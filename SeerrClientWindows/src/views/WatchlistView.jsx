import React from 'react';

export default function WatchlistView({
  watchlist, onSelect,
}) {
  return (
    <>
      <div className="section-header">
        <div className="section-title">Watchlist</div>
      </div>
      {watchlist.length === 0 ? (
        <div style={{ fontSize: 14, color: 'var(--muted)', paddingTop: 12 }}>
          Nothing saved yet — click any movie or show and hit Save to Watchlist.
        </div>
      ) : (
        <div className="poster-grid">
          {watchlist.map((item) => (
            <div key={`wl-${item.mediaType}-${item.id}`} className="poster-card" style={{ width: 'auto' }} onClick={() => onSelect(item)}>
              <div className="poster-frame">
                {item.posterPath && <img loading="lazy" decoding="async" src={`https://image.tmdb.org/t/p/w342${item.posterPath}`} alt={item.title || item.name} />}
              </div>
              <div className="poster-title">{item.title || item.name}</div>
              <div className="poster-sub">{(item.releaseDate || item.firstAirDate || '').slice(0, 4)}</div>
            </div>
          ))}
        </div>
      )}
    </>
  );
}
