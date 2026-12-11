// Turns a rendered preview into the file App Store Connect takes, with media-core's delivery
// tools: encodes it to the Mac App Store app preview spec (1920×1080, at most 30 fps, H.264 High,
// limited-range yuv420p, a stereo AAC track), checks the result against that spec, and writes the
// poster frame next to it as a PNG to look at before uploading.
// Usage: node finalize.mjs <rendered.mp4> <final.mp4> [poster seconds, default 0]
// Output: <final.mp4> and <final>-poster.png. Prints the check and the poster's timecode (the
// value for App Store Connect's previewFrameTimeCode), and exits 1 when the file misses the spec.
import { transcodeToSpec, extractFrame, secondsToTimecode } from '@pixerate/media-core';

// Apple's rules for a Mac app preview (scripts/app_preview/README.md). Check the source before
// uploading; this moves to a shared preset with Pixerate/circus#57.
const MAC_APP_STORE_PREVIEW = {
  id: 'mac-app-store-preview',
  label: 'Mac App Store app preview',
  source: 'https://developer.apple.com/help/app-store-connect/reference/app-preview-specifications',
  checkedOn: '2026-12-11',
  width: 1920,
  height: 1080,
  durationSeconds: { min: 15, max: 30 },
  maxFps: 30,
  videoCodec: 'h264',
  profile: 'high',
  pixelFormat: 'yuv420p',
  audio: 'stereo-aac',
  maxBytes: 500e6,
  posterFrame: true,
};
// The frame rate render.swift writes.
const FPS = 30;
// ffmpeg and ffprobe from PATH: the installer packages aren't installed for the preview.
const tools = { ffmpegPath: 'ffmpeg', ffprobePath: 'ffprobe' };

const [input, output, posterArg] = process.argv.slice(2);
const posterTimecode = secondsToTimecode(Number(posterArg ?? 0), FPS);
const check = await transcodeToSpec(input, output, MAC_APP_STORE_PREVIEW, { ...tools, crf: 17, preset: 'slow', posterTimecode });
const posterPath = output.replace(/\.mp4$/, '') + '-poster.png';
const poster = check.ok ? await extractFrame(output, posterTimecode, posterPath, tools) : undefined;
const { probe } = check;
console.log(JSON.stringify({
  output,
  duration: probe.durationSeconds,
  size: `${probe.width}×${probe.height}`,
  fps: probe.fps,
  video: `${probe.videoCodec} ${probe.videoProfile} ${probe.pixelFormat}`,
  audio: `${probe.audioCodec} ${probe.audioChannels}ch ${probe.sampleRate} Hz`,
  megabytes: Number((probe.sizeBytes / 1e6).toFixed(1)),
  megabitsPerSecond: Number((probe.bitrate / 1e6).toFixed(1)),
  poster: poster ? { previewFrameTimeCode: poster.timecode, file: posterPath } : undefined,
  problems: check.problems,
}, null, 2));
process.exit(check.ok ? 0 : 1);
