// Plays a score on the assembled program and writes the INTE output as a WAV.
// usage: bun tools/render.ts <score.txt> <out.wav>
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { asm } from "asm8080";
import { CPU_HZ, type Edge, Machine } from "../tests/machine";

const RATE = 44100;
const OVERSAMPLE = 8;
const TAPS = 16 * OVERSAMPLE; // half length of the decimation filter

/** Average level in each short slot: exact for pulses of any width. */
function slots(edges: Edge[], start: number, ticks: number): Float32Array {
  const step = CPU_HZ / (RATE * OVERSAMPLE);
  const result = new Float32Array(Math.ceil(ticks / step) + 1);
  for (let i = 0; i + 1 < edges.length; i++) {
    if (!edges[i].level) continue;
    let from = (edges[i].tick - start) / step;
    const to = (edges[i + 1].tick - start) / step;
    while (from < to) {
      const slot = Math.floor(from);
      const end = Math.min(slot + 1, to);
      result[slot] += end - from;
      from = end;
    }
  }
  return result;
}

/** Windowed-sinc low-pass at 18 kHz and decimation, then a DC blocker. */
function decimate(input: Float32Array): Float32Array {
  const cutoff = 18000 / (RATE * OVERSAMPLE);
  const kernel = new Float32Array(2 * TAPS + 1);
  for (let i = -TAPS; i <= TAPS; i++) {
    const x = 2 * Math.PI * cutoff * i;
    const sinc = i ? Math.sin(x) / (Math.PI * i) : 2 * cutoff;
    kernel[i + TAPS] = sinc * (0.5 + 0.5 * Math.cos((Math.PI * i) / TAPS));
  }
  const result = new Float32Array(Math.floor(input.length / OVERSAMPLE));
  let previous = 0;
  let value = 0;
  for (let n = 0; n < result.length; n++) {
    let sum = 0;
    for (let i = 0; i < kernel.length; i++)
      sum += (input[n * OVERSAMPLE + i - TAPS] ?? 0) * kernel[i];
    value = sum - previous + 0.998 * value;
    previous = sum;
    result[n] = value;
  }
  return result;
}

function wav(samples: Float32Array): Buffer {
  const peak = samples.reduce((max, x) => Math.max(max, Math.abs(x)), 1e-9);
  const file = Buffer.alloc(44 + samples.length * 2);
  file.write("RIFF", 0);
  file.writeUInt32LE(file.length - 8, 4);
  file.write("WAVEfmt ", 8);
  file.writeUInt32LE(16, 16);
  file.writeUInt16LE(1, 20); // PCM
  file.writeUInt16LE(1, 22); // mono
  file.writeUInt32LE(RATE, 24);
  file.writeUInt32LE(RATE * 2, 28);
  file.writeUInt16LE(2, 32);
  file.writeUInt16LE(16, 34);
  file.write("data", 36);
  file.writeUInt32LE(samples.length * 2, 40);
  samples.forEach((x, i) =>
    file.writeInt16LE(Math.round((x / peak) * 29000), 44 + i * 2),
  );
  return file;
}

const [scoreName, wavName] = process.argv.slice(2);
if (!wavName) throw new Error("usage: render.ts <score.txt> <out.wav>");

const source = readFileSync(join(import.meta.dir, "../src/pms.asm"), "utf8");
const machine = new Machine(new Uint8Array(asm(source)[0].data));
machine.score(readFileSync(scoreName, "utf8"));
const answer = machine.line("S");
if (answer.includes("++")) throw new Error(answer.split("\x07")[0]);

const start = machine.ticks;
machine.line("R");
const ticks = machine.ticks - start;
writeFileSync(wavName, wav(decimate(slots(machine.edges, start, ticks))));
console.log(`${wavName}: ${(ticks / CPU_HZ).toFixed(1)} s`);
