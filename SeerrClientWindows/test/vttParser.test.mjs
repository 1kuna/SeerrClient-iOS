import assert from 'node:assert/strict';
import test from 'node:test';
import { buildSubtitleTracks, findActiveCueText, parseVTT } from '../src/components/vttParser.mjs';

test('parses WebVTT cues with italics, entities, and hour/minute timestamps', () => {
  const sample = [
    'WEBVTT',
    '',
    '1',
    '00:00:35.436 --> 00:00:39.707 align:center',
    '<i>♪ Once upon</i>',
    '<i>a midnight &amp; dreary ♪</i>',
    '',
    '01:02:03.500 --> 01:02:05.000',
    '{\\an8}One hour in',
  ].join('\n');

  const cues = parseVTT(sample);
  assert.equal(cues.length, 2);
  assert.equal(cues[0].text, '♪ Once upon\na midnight & dreary ♪');
  assert.equal(findActiveCueText(cues, 36.0), '♪ Once upon\na midnight & dreary ♪');
  assert.equal(findActiveCueText(cues, 40.0), '');
  assert.equal(findActiveCueText(cues, 3724.0), 'One hour in');
});

test('sorts instant external subtitle tracks ahead of slow embedded mov_text tracks and preserves ApiKey', () => {
  const streams = [
    { Type: 'Video', Index: 0 },
    { Type: 'Subtitle', Index: 3, Codec: 'mov_text', Language: 'eng', DisplayTitle: 'English - Default - MOV_TEXT', IsTextSubtitleStream: true, IsExternal: false },
    { Type: 'Subtitle', Index: 0, Codec: 'subrip', Language: 'eng', DisplayTitle: 'English - SUBRIP - External', IsTextSubtitleStream: true, IsExternal: true },
    { Type: 'Subtitle', Index: 4, Codec: 'pgssub', Language: 'eng', DisplayTitle: 'English PGS', IsTextSubtitleStream: false, IsExternal: false },
  ];
  const tracks = buildSubtitleTracks(streams, 'item-1', {
    streamURL: 'http://192.168.0.64:8096/Videos/item-1/stream?Static=true&MediaSourceId=src-1&ApiKey=tok123',
    mediaSourceId: 'src-1',
  });

  assert.equal(tracks.length, 2);
  assert.equal(tracks[0].index, 0);
  assert.equal(tracks[0].label, 'English');
  assert.equal(tracks[0].url, 'http://192.168.0.64:8096/Videos/item-1/src-1/Subtitles/0/0/Stream.vtt?api_key=tok123');
  assert.equal(tracks[1].index, 3);
  assert.equal(tracks[1].label, 'English (Embedded)');
});
