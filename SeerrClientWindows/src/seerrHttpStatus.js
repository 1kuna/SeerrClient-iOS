export function seerrHttpStatus(err) {
  const m = (err?.message || '').match(/(?:^|: Error: )Seerr HTTP (\d+):/);
  return m ? Number(m[1]) : null;
}
