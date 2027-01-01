import React from 'react';
import { AlertTriangle, Bookmark, Play, X } from 'lucide-react';
import { formatBytes, formatSpeed, formatETA, formatPlayNowBuffer } from '../downloadHelpers.mjs';

export default function DownloadsView({
  activeDownloads, queuedRequests, movingRequestIds, moveQueuedToWatchlist,
  refreshDownloads, findSavedPlayNowProgress, startPlayback,
}) {
  return (
    <>
      {activeDownloads.length === 0 && queuedRequests.length === 0 ? (
        <div style={{ fontSize: 14, color: 'var(--muted)', paddingTop: 12 }}>No active downloads</div>
      ) : (
        <>
          {activeDownloads.length > 0 && (
            <>
              <div className="section-header">
                <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                  <div className="section-title">Downloading</div>
                </div>
              </div>
              <div style={{ display: 'flex', flexDirection: 'column', gap: 12, marginBottom: 28 }}>
                {activeDownloads.map((dl) => {
                  const pn = dl.playNow;
                  const { threshPct, bufferLabel } = formatPlayNowBuffer(pn);
                  return (
                    <div key={dl.id} className="glass-card" style={{ padding: 18 }}>
                      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
                        <div style={{ fontWeight: 700 }}>{dl.title}</div>
                        <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                          {pn?.readyToStart && pn.streamURL && (
                            <button
                              className="btn-primary"
                              style={{ padding: '6px 14px', fontSize: 12, background: 'linear-gradient(135deg, #16a34a, #22c55e)', borderColor: 'rgba(74,222,128,0.5)' }}
                              onClick={() => {
                                const saved = findSavedPlayNowProgress(dl);
                                startPlayback({
                                  Id: 'playnow',
                                  Name: dl.title,
                                  tmdbId: dl.tmdbId,
                                  mediaType: dl.mediaType,
                                  playNowHash: pn.hash,
                                  directHLSURL: pn.streamURL,
                                  durationSeconds: pn.durationSeconds,
                                  handoffResumeSeconds: saved?.positionSeconds > 15 ? saved.positionSeconds : undefined,
                                });
                              }}
                            >
                              <Play size={13} fill="white" /> Play Now
                            </button>
                          )}
                          <div style={{ fontWeight: 700, color: pn?.readyToStart ? '#4ade80' : '#60a5fa' }}>{(dl.progress * 100).toFixed(1)}%</div>
                        </div>
                      </div>
                      <div style={{ position: 'relative', marginBottom: 10 }}>
                        <div className="progress-track">
                          <div
                            className="progress-fill"
                            style={{
                              width: `${Math.round(dl.progress * 100)}%`,
                              background: pn?.readyToStart ? 'linear-gradient(90deg, #16a34a, #4ade80)' : undefined,
                            }}
                          />
                        </div>
                        {threshPct != null && (
                          <div
                            title={`Ready to Start at ${threshPct}%`}
                            style={{
                              position: 'absolute',
                              top: -3,
                              left: `${threshPct}%`,
                              width: 3,
                              height: 11,
                              borderRadius: 2,
                              background: pn?.readyToStart ? '#4ade80' : '#ffffff',
                              boxShadow: '0 0 6px rgba(0,0,0,0.8)',
                            }}
                          />
                        )}
                      </div>
                      <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, color: 'var(--muted)' }}>
                        <span>
                          {formatBytes(dl.downloaded)} / {formatBytes(dl.size)}
                          {bufferLabel}
                        </span>
                        <span>
                          {formatSpeed(dl.speed) ? `${formatSpeed(dl.speed)} · ` : ''}
                          {formatETA(dl.eta) || dl.timeLeft || 'Downloading…'}
                        </span>
                      </div>
                    </div>
                  );
                })}
              </div>
            </>
          )}

          {queuedRequests.length > 0 && (
            <>
              <div className="section-header">
                <div className="section-title">Queued</div>
              </div>
              <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                {queuedRequests.map((q) => (
                  <div
                    key={q.id}
                    className="glass-card"
                    style={{
                      padding: 14,
                      display: 'flex',
                      alignItems: 'center',
                      gap: 14,
                      ...(q.isStuck ? { borderColor: 'rgba(245,158,11,0.45)', background: 'rgba(245,158,11,0.07)' } : {}),
                    }}
                  >
                    {q.posterPath && (
                      <img
                        src={`https://image.tmdb.org/t/p/w154${q.posterPath}`}
                        alt={q.title}
                        style={{ width: 42, height: 63, borderRadius: 8, objectFit: 'cover' }}
                      />
                    )}
                    <div style={{ flex: 1, minWidth: 0 }}>
                      <div style={{ fontWeight: 700, fontSize: 14, display: 'flex', alignItems: 'center', gap: 6 }}>
                        {q.isStuck && <AlertTriangle size={15} color="#fbbf24" />}
                        {q.title}
                      </div>
                      <div style={{ fontSize: 12.5, color: q.isStuck ? '#fde68a' : 'var(--muted)', marginTop: 3 }}>
                        {!q.isStuck
                          ? 'Finding best quality…'
                          : q.noDigitalRelease
                            ? 'Still in theaters — not available in HD yet'
                            : 'Not available in HD yet'}
                      </div>
                    </div>
                    <div style={{ display: 'flex', gap: 8 }}>
                      {q.isStuck && q.tmdbId && (
                        <button
                          className="btn-secondary"
                          style={{ padding: '6px 12px', fontSize: 12, color: '#93c5fd', borderColor: 'rgba(96,165,250,0.4)' }}
                          disabled={movingRequestIds.has(q.id)}
                          onClick={() => moveQueuedToWatchlist(q)}
                        >
                          <Bookmark size={13} /> {movingRequestIds.has(q.id) ? 'Moving…' : 'Move to Watchlist'}
                        </button>
                      )}
                      {!q.isPending && (
                        <button
                          className="btn-secondary"
                          style={{ padding: '6px 12px', fontSize: 12, color: '#f87171', borderColor: 'rgba(248,113,113,0.35)' }}
                          disabled={movingRequestIds.has(q.id)}
                          onClick={async () => {
                            await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/request/${q.id}` }).catch(() => {});
                            if (q.mediaId) {
                              await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/media/${q.mediaId}` }).catch(() => {});
                            }
                            refreshDownloads();
                          }}
                        >
                          Cancel
                        </button>
                      )}
                    </div>
                  </div>
                ))}
              </div>
            </>
          )}
        </>
      )}
    </>
  );
}

export function DownloadToast({ toast, movingRequestIds, moveQueuedToWatchlist, onDismiss, onView }) {
  return (
    <div
      className="glass-card"
      style={{
        position: 'fixed',
        bottom: 22,
        right: 22,
        width: 390,
        padding: 16,
        zIndex: 80,
        background: 'rgba(18, 24, 38, 0.94)',
        borderColor: 'rgba(245, 158, 11, 0.5)',
        display: 'flex',
        flexDirection: 'column',
        gap: 10,
      }}
    >
      <div style={{ display: 'flex', alignItems: 'flex-start', justifyContent: 'space-between', gap: 10 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 700, fontSize: 13.5, color: '#fde68a' }}>
          <AlertTriangle size={16} color="#fbbf24" /> {toast.title}
        </div>
        <button className="win-btn" style={{ width: 24, height: 24 }} onClick={onDismiss}>
          <X size={14} />
        </button>
      </div>
      <div role={toast.error ? 'alert' : undefined} style={{ fontSize: 12.5, color: 'var(--muted)', lineHeight: 1.45 }}>{toast.body}</div>
      <div style={{ display: 'flex', gap: 8 }}>
        {toast.request?.tmdbId && (
          <button
            className="btn-primary"
            style={{ flex: 1, padding: '7px 12px', fontSize: 12 }}
            disabled={movingRequestIds.has(toast.request.id)}
            onClick={async () => {
              const moved = await moveQueuedToWatchlist(toast.request);
              if (moved) onDismiss();
            }}
          >
            <Bookmark size={13} /> {movingRequestIds.has(toast.request.id) ? 'Moving…' : 'Move to Watchlist'}
          </button>
        )}
        {onView && (
          <button className="btn-secondary" style={{ padding: '7px 12px', fontSize: 12 }} onClick={onView}>
            View
          </button>
        )}
      </div>
    </div>
  );
}
