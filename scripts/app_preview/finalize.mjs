// Turns a rendered preview into the file App Store Connect takes, with media-core: re-encodes it
// with x264 (High profile, yuv420p, 30 fps, keeping the silent stereo AAC track), then probes the
// result and checks it against Apple's app preview rules for a Mac preview.
// Usage: node finalize.mjs <rendered.mp4> <final.mp4>
import { VideoTranscodingService, probeMediaWithCli, resolveFFprobePath } from '@pixerate/media-core';

const [input, output] = process.argv.slice(2);
const transcoder = new VideoTranscodingService('ffmpeg');
await transcoder.compressVideo(input, output, { videoCodec: 'libx264', audioCodec: 'copy', crf: 17, preset: 'slow' });
const info = await probeMediaWithCli(output, await resolveFFprobePath());
const duration = info.durationSeconds;
const problems = [];
if (info.width !== 1920 || info.height !== 1080) problems.push(`size ${info.width}×${info.height}, not 1920×1080`);
if (!(duration >= 15 && duration <= 30)) problems.push(`${duration}s long; previews run 15–30s`);
if (info.fps > 30.01) problems.push(`${info.fps} fps; at most 30`);
if (info.videoCodec !== 'h264') problems.push(`video is ${info.videoCodec}, not H.264`);
if (info.audioCodec !== 'aac' || info.audioChannels !== 2) problems.push(`audio is ${info.audioCodec} ${info.audioChannels}ch, not stereo AAC`);
if (info.sizeBytes > 500e6) problems.push('over 500 MB');
console.log(JSON.stringify({ output, duration, size: `${info.width}×${info.height}`, fps: info.fps, video: info.videoCodec,
  audio: `${info.audioCodec} ${info.audioChannels}ch ${info.sampleRate} Hz`, megabytes: Number((info.sizeBytes / 1e6).toFixed(1)),
  megabitsPerSecond: Number((info.bitrate / 1e6).toFixed(1)), problems }, null, 2));
process.exit(problems.length ? 1 : 0);
