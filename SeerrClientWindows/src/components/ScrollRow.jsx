import React, { useCallback, useEffect, useRef, useState } from 'react';
import { ChevronLeft, ChevronRight } from 'lucide-react';

export default function ScrollRow({ children, label = 'items', itemCount = 0, arrowTop }) {
  const rowRef = useRef(null);
  const [canLeft, setCanLeft] = useState(false);
  const [canRight, setCanRight] = useState(false);

  const updateEdges = useCallback(() => {
    const el = rowRef.current;
    if (!el) return;
    const maxScroll = Math.max(0, el.scrollWidth - el.clientWidth);
    setCanLeft(el.scrollLeft > 4);
    setCanRight(maxScroll - el.scrollLeft > 4);
  }, []);

  useEffect(() => {
    updateEdges();
    const raf = typeof requestAnimationFrame === 'function' ? requestAnimationFrame(updateEdges) : null;
    const el = rowRef.current;
    if (!el) return () => { if (raf != null) cancelAnimationFrame(raf); };

    el.addEventListener('scroll', updateEdges, { passive: true });
    window.addEventListener('resize', updateEdges);
    let ro = null;
    if (typeof ResizeObserver === 'function') {
      ro = new ResizeObserver(updateEdges);
      ro.observe(el);
    }
    return () => {
      if (raf != null) cancelAnimationFrame(raf);
      el.removeEventListener('scroll', updateEdges);
      window.removeEventListener('resize', updateEdges);
      ro?.disconnect();
    };
  }, [updateEdges, itemCount]);

  const scrollByPage = useCallback((direction) => {
    const el = rowRef.current;
    if (!el) return;
    const step = Math.max(240, Math.floor(el.clientWidth * 0.82));
    if (typeof el.scrollBy === 'function') {
      el.scrollBy({ left: direction * step, behavior: 'smooth' });
    } else {
      el.scrollLeft = Math.max(0, el.scrollLeft + direction * step);
      updateEdges();
    }
  }, [updateEdges]);

  const arrowStyle = arrowTop != null ? { top: arrowTop } : undefined;

  return (
    <div className={`poster-row-wrap${canLeft ? ' can-left' : ''}${canRight ? ' can-right' : ''}`}>
      {canLeft && (
        <button
          type="button"
          className="shelf-arrow shelf-arrow-left"
          style={arrowStyle}
          onClick={() => scrollByPage(-1)}
          aria-label={`Scroll ${label} left`}
        >
          <ChevronLeft size={22} />
        </button>
      )}
      <div ref={rowRef} className="poster-row">
        {children}
      </div>
      {canRight && (
        <button
          type="button"
          className="shelf-arrow shelf-arrow-right"
          style={arrowStyle}
          onClick={() => scrollByPage(1)}
          aria-label={`Scroll ${label} right`}
        >
          <ChevronRight size={22} />
        </button>
      )}
    </div>
  );
}
