import React from 'react';

export default function SearchView({
  searchQuery, setSearchQuery, searchResults, onSelect,
}) {
  return (
    <>
      <div style={{ marginBottom: 22 }}>
        <input
          className="input"
          placeholder="Search movies & TV shows to request…"
          value={searchQuery}
          onChange={(e) => setSearchQuery(e.target.value)}
          autoFocus
          style={{ fontSize: 16, padding: '14px 18px' }}
        />
      </div>
      <div className="poster-grid">
        {searchResults.map((item) => (
          <div key={`${item.mediaType}-${item.id}`} className="poster-card" onClick={() => onSelect(item)}>
            <div className="poster-frame">
              {item.posterPath && <img loading="lazy" decoding="async" src={`https://image.tmdb.org/t/p/w342${item.posterPath}`} alt={item.title || item.name} />}
              <div className="poster-badges">
                {item.mediaInfo?.status === 5 && <span className="badge green">Available</span>}
              </div>
            </div>
            <div className="poster-title">{item.title || item.name}</div>
            <div className="poster-sub">{(item.releaseDate || item.firstAirDate || '').slice(0, 4)}</div>
          </div>
        ))}
      </div>
    </>
  );
}
